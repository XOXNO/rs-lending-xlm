import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.CrossContract
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import FixedPoint
import Audit

/-! # Cross-Contract Protocol Flows, Mock Swap-Aggregator & Strategy Soundness

Formalizes and verifies the lending protocol call graph over `SorobanLeanAeneas` and `SorobanLean.Host`
without importing colliding `PoolAeneas` and `ControllerAeneas` extractions together. -/

namespace SorobanBridge.ProtocolFlows

open Aeneas Aeneas.Std Result SorobanLean.Host SorobanLean.SDK SorobanLeanAeneas
open SorobanLeanAeneas.HostBridge SorobanLeanAeneas.SacConservation SorobanLeanAeneas.CrossContract
open SorobanLeanAeneas.ConcreteWitness SorobanLeanAeneas.ResultLemmas

/-! ## 1. Protocol Contracts, Storage Codecs & Shared Combinators -/

section ProtocolModel

/-- Basis-point denominator (`10_000`, `common::constants::BPS`). -/
def BPS : Int := 10000

/-- WAD fixed-point scale (`10^18`, `common::constants::WAD`). -/
def WAD : Int := 10^18

/-- Bad-debt socialization USD ceiling (`5 WAD`, `BAD_DEBT_USD_THRESHOLD`). -/
def BAD_DEBT_USD_THRESHOLD : Int := 5 * WAD

/-- Convert raw token amount with `decimals` and WAD USD `priceWad` into WAD USD. -/
def assetUsdWad (amount priceWad : Int) (decimals : Nat) : Int :=
  (amount * priceWad) / ((10 : Int) ^ decimals)

/-- Convert WAD USD valuation into raw token units given `priceWad > 0` and `decimals`. -/
def usdWadToAsset (usdWad priceWad : Int) (decimals : Nat) : Int :=
  (usdWad * ((10 : Int) ^ decimals)) / priceWad

/-- Ceiling integer division `(num + den - 1) / den` (`Bps::apply_to_ray_ceil`). -/
def ceilDiv (num den : Int) : Int :=
  (num + den - 1) / den

/-- WAD USD health check (`ltBps` for liquidation, `ltvBps` for solvency). -/
def isHealthyUsdWad (col debt : Int) (thresholdBps : Nat)
    (colPriceWad debtPriceWad : Int) (colDec debtDec : Nat) : Bool :=
  decide (assetUsdWad debt debtPriceWad debtDec * BPS ≤
    assetUsdWad col colPriceWad colDec * (thresholdBps : Int))

/-- Bad-debt socialization predicate (`is_socializable_bad_debt`): strict insolvency and `col ≤ 5 WAD`. -/
def isSocializableBadDebt (totalDebtUsdWad totalColUsdWad : Int) : Bool :=
  decide (totalDebtUsdWad > totalColUsdWad ∧ totalColUsdWad ≤ BAD_DEBT_USD_THRESHOLD)

/-- Maximum combined swap fee in bps (`10%`, `swap-aggregator::constants::FEE_CAP`). -/
def SWAP_FEE_CAP : Nat := 1000

/-- Rescaling factor from 27-decimal RAY supply index to 12-decimal DeFindex PPS. -/
def PPS_SCALE : Int := 10^15

/-- Distinct contract identities participating in the protocol's financial flows. -/
structure ProtocolAddrs where
  userId : Auth.ContractId
  poolId : Auth.ContractId
  controllerId : Auth.ContractId
  swapAggregatorId : Auth.ContractId
  feeRecipientId : Auth.ContractId
  defindexId : Auth.ContractId
  deriving DecidableEq, Repr

/-- Core 5-party conservation set `{user, pool, controller, swap_aggregator, fee_recipient}`. -/
def ProtocolAddrs.fiveParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId]

/-- Extended 6-party conservation set including the DeFindex strategy vault adapter. -/
def ProtocolAddrs.allParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId, a.defindexId]

/-- Pairwise distinctness of all protocol participants. -/
def ProtocolAddrs.Distinct (a : ProtocolAddrs) : Prop := a.allParties.Nodup

theorem ProtocolAddrs.fiveParties_nodup {a : ProtocolAddrs} (h : a.Distinct) : a.fiveParties.Nodup := by
  simp only [ProtocolAddrs.Distinct, ProtocolAddrs.allParties, ProtocolAddrs.fiveParties,
    List.nodup_cons, List.mem_cons, List.not_mem_nil, or_false, not_or] at h ⊢
  tauto

private theorem dist_pairs {a : ProtocolAddrs} (h : a.Distinct) :
    (a.userId ≠ a.poolId ∧ a.userId ≠ a.controllerId ∧ a.userId ≠ a.swapAggregatorId ∧
     a.userId ≠ a.feeRecipientId ∧ a.userId ≠ a.defindexId) ∧
    (a.poolId ≠ a.controllerId ∧ a.poolId ≠ a.swapAggregatorId ∧
     a.poolId ≠ a.feeRecipientId ∧ a.poolId ≠ a.defindexId) ∧
    (a.controllerId ≠ a.swapAggregatorId ∧ a.controllerId ≠ a.feeRecipientId ∧
     a.controllerId ≠ a.defindexId) ∧
    (a.swapAggregatorId ≠ a.feeRecipientId ∧ a.swapAggregatorId ≠ a.defindexId) ∧
    (a.feeRecipientId ≠ a.defindexId) := by
  simpa [ProtocolAddrs.Distinct, ProtocolAddrs.allParties, List.nodup_cons,
    List.mem_cons, List.not_mem_nil, or_false, not_or] using h

private theorem dist_UP {a : ProtocolAddrs} (h : a.Distinct) : a.userId ≠ a.poolId := (dist_pairs h).1.1
private theorem dist_UC {a : ProtocolAddrs} (h : a.Distinct) : a.userId ≠ a.controllerId := (dist_pairs h).1.2.1
private theorem dist_UD {a : ProtocolAddrs} (h : a.Distinct) : a.userId ≠ a.defindexId := (dist_pairs h).1.2.2.2.2
private theorem dist_PC {a : ProtocolAddrs} (h : a.Distinct) : a.poolId ≠ a.controllerId := (dist_pairs h).2.1.1
private theorem dist_DP {a : ProtocolAddrs} (h : a.Distinct) : a.defindexId ≠ a.poolId := (dist_pairs h).2.1.2.2.2.symm
private theorem dist_DC {a : ProtocolAddrs} (h : a.Distinct) : a.defindexId ≠ a.controllerId := (dist_pairs h).2.2.1.2.2.symm
private theorem dist_CSw {a : ProtocolAddrs} (h : a.Distinct) : a.controllerId ≠ a.swapAggregatorId := (dist_pairs h).2.2.1.1
private theorem dist_CFr {a : ProtocolAddrs} (h : a.Distinct) : a.controllerId ≠ a.feeRecipientId := (dist_pairs h).2.2.1.2.1
private theorem dist_SwFr {a : ProtocolAddrs} (h : a.Distinct) : a.swapAggregatorId ≠ a.feeRecipientId := (dist_pairs h).2.2.2.1.1

/-- Token SAC contract is distinct from all protocol logic contracts (`pool`, `controller`, `swap`, `defindex`). -/
def TokenDisjointFromContracts (a : ProtocolAddrs) (tokenId : Auth.ContractId) : Prop :=
  tokenId ≠ a.poolId ∧ tokenId ≠ a.controllerId ∧ tokenId ≠ a.swapAggregatorId ∧ tokenId ≠ a.defindexId

/-- Hub-asset market key `(hub_id, asset)`. -/
structure MarketKey where
  hubId : Nat
  assetId : Auth.ContractId
  deriving DecidableEq, Repr

/-- Pool market accounting state persisted under `poolId`. -/
structure PoolMarketState where
  cash : Int
  totalSupplied : Int
  totalBorrowed : Int
  revenue : Int
  supplyIndex : Int
  borrowIndex : Int
  flashloanFeeBps : Nat
  isFlashloanable : Bool
  deriving DecidableEq, Repr

/-- Controller account state persisted under `controllerId` (single & dual-leg positions). -/
structure AccountPositionState where
  owner : Auth.ContractId
  collateral : Int
  debt : Int
  collateralAlt : Int
  debtAlt : Int
  ltvBps : Nat
  ltBps : Nat
  colPrice : Int
  debtPrice : Int
  colAltPrice : Int
  debtAltPrice : Int
  deriving DecidableEq, Repr

def AccountPositionState.totalCollateralVal (a : AccountPositionState) : Int :=
  a.collateral * a.colPrice + a.collateralAlt * a.colAltPrice

def AccountPositionState.totalDebtVal (a : AccountPositionState) : Int :=
  a.debt * a.debtPrice + a.debtAlt * a.debtAltPrice

def AccountPositionState.isHealthyLtv (a : AccountPositionState) : Bool :=
  decide (a.totalDebtVal * BPS ≤ a.totalCollateralVal * (a.ltvBps : Int))

/-- Persistent storage codec for Pool market state under `poolId`. -/
def poolMarketCodec : Storage.Codec MarketKey RuntimeVal PoolMarketState RuntimeVal HostError where
  encodeKey k := .vector [.symbol "Market".toUTF8, .u32 (BitVec.ofNat 32 k.hubId), .contractAddress k.assetId]
  encodeValue m := .vector
    [ .int128 .signed (BitVec.ofInt 128 m.cash), .int128 .signed (BitVec.ofInt 128 m.totalSupplied),
      .int128 .signed (BitVec.ofInt 128 m.totalBorrowed), .int128 .signed (BitVec.ofInt 128 m.revenue),
      .int128 .signed (BitVec.ofInt 128 m.supplyIndex), .int128 .signed (BitVec.ofInt 128 m.borrowIndex),
      .u32 (BitVec.ofNat 32 m.flashloanFeeBps), .bool m.isFlashloanable ]
  decodeValue
    | .vector [.int128 .signed c, .int128 .signed s, .int128 .signed b, .int128 .signed r,
        .int128 .signed si, .int128 .signed bi, .u32 fl, .bool en] =>
      .ok ⟨c.toInt, s.toInt, b.toInt, r.toInt, si.toInt, bi.toInt, fl.toNat, en⟩
    | _ => .error HostError.unexpectedType

/-- Persistent storage codec for Controller account state under `controllerId`. -/
def controllerAccountCodec : Storage.Codec Nat RuntimeVal AccountPositionState RuntimeVal HostError where
  encodeKey aid := .vector [.symbol "CtrlAccount".toUTF8, .u64 (BitVec.ofNat 64 aid)]
  encodeValue a := .vector
    [ .contractAddress a.owner, .int128 .signed (BitVec.ofInt 128 a.collateral),
      .int128 .signed (BitVec.ofInt 128 a.debt), .int128 .signed (BitVec.ofInt 128 a.collateralAlt),
      .int128 .signed (BitVec.ofInt 128 a.debtAlt), .u32 (BitVec.ofNat 32 a.ltvBps),
      .u32 (BitVec.ofNat 32 a.ltBps), .int128 .signed (BitVec.ofInt 128 a.colPrice),
      .int128 .signed (BitVec.ofInt 128 a.debtPrice), .int128 .signed (BitVec.ofInt 128 a.colAltPrice),
      .int128 .signed (BitVec.ofInt 128 a.debtAltPrice) ]
  decodeValue
    | .vector [.contractAddress ow, .int128 .signed col, .int128 .signed dbt, .int128 .signed col2,
        .int128 .signed dbt2, .u32 ltv, .u32 lt, .int128 .signed cp, .int128 .signed dp,
        .int128 .signed cp2, .int128 .signed dp2] =>
      .ok ⟨ow, col.toInt, dbt.toInt, col2.toInt, dbt2.toInt, ltv.toNat, lt.toNat, cp.toInt, dp.toInt, cp2.toInt, dp2.toInt⟩
    | _ => .error HostError.unexpectedType

/-- Persistent storage codec for SwapAggregator accrued fee bucket under `swapAggregatorId`. -/
def swapFeeCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "AdminFee".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

/-- Persistent storage codec for DeFindex `VaultAccount(vault) ↦ accountId` under `defindexId`. -/
def vaultAccountCodec : Storage.Codec StellarAsset.Address RuntimeVal Nat RuntimeVal HostError where
  encodeKey vault := .vector [.symbol "VaultAccount".toUTF8, vault.value]
  encodeValue aid := .u64 (BitVec.ofNat 64 aid)
  decodeValue | .u64 v => .ok v.toNat | _ => .error HostError.unexpectedType

theorem vaultAccountCodec_encodeKey_injective {v₁ v₂ : StellarAsset.Address}
    (h : vaultAccountCodec.encodeKey v₁ = vaultAccountCodec.encodeKey v₂) : v₁ = v₂ := by
  cases v₁ <;> cases v₂ <;> simp [vaultAccountCodec, StellarAsset.Address.value] at h ⊢
  all_goals exact h

private theorem commitAccountEmit_spec {addrs : ProtocolAddrs} {env eMid next : EnvState}
    {accountId : Nat} {nextAccount : AccountPositionState} {topic : String} {evData : RuntimeVal}
    (hSet : storageSetOn env addrs.controllerId controllerAccountCodec accountId nextAccount = ok eMid)
    (hEmit : emitEventOn eMid addrs.controllerId [.symbol topic.toUTF8] evData = ok next) :
    next.ctx = env.ctx ∧
    (∀ tok, tok ≠ addrs.controllerId → ∀ p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    (∀ slot, slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol topic.toUTF8], evData, false, true⟩] := by
  obtain ⟨e', hEq, hCtx, hStore, hEv⟩ := emitEventOn_spec eMid addrs.controllerId [.symbol topic.toUTF8] evData
  rw [hEq] at hEmit; simp only [ok.injEq] at hEmit; subst e'
  exact ⟨hCtx.trans (storageSetOn_preserves_ctx hSet), fun tok hNe p => by rw [hStore, storageSetOn_preserves_sacBal hNe.symm hSet p],
    fun slot hNe => by rw [hStore, storageSetOn_preserves_other_slots hSet slot hNe], ⟨eMid.state.events.toList, hEv⟩⟩

end ProtocolModel

local macro "step_auth" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireAuth _ _) (fun _ => ?_))
local macro "step_cond" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireCond _) (fun _ => ?_))
local macro "step_sac" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _) (fun _ => ?_))
local macro "step_grant" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _) (fun _ => ?_))
local macro "step_we" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_invokeWriteEmit _ _ _ _ _ _ _ _ _) (fun _ => ?_))
local macro "step_twe" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _) (fun _ => ?_))

/-! ## 2. Controller ↔ Pool Multi-Contract Flows & Reentrancy Soundness -/

section ControllerPoolFlows

/-! ### 2.1 Controller Supply Flow (`contracts/controller/src/positions/supply.rs` + `pool/src/ops/supply.rs`) -/

structure SupplyRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  market : PoolMarketState
  account : AccountPositionState

def controllerSupplyFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SupplyRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amount))
  let e2 ← sacTransferOn e1 req.tokenId caller (.contract addrs.poolId) req.amount
  let nextMarket : PoolMarketState :=
    { req.market with cash := req.market.cash + req.amount, totalSupplied := req.market.totalSupplied + req.amount }
  let e3 ← invokeWriteEmit e2 addrs.poolId "supply" [StellarAsset.intValue req.amount]
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket "pool_supply" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState := { req.account with collateral := req.account.collateral + req.amount }
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e5 ← emitEventOn e4 addrs.controllerId [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount), e5)

theorem controllerSupplyFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SupplyRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerSupplyFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem controllerSupplyFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SupplyRequest) (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerSupplyFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ mOut.cash = req.market.cash + req.amount ∧ aOut.collateral = req.account.collateral + req.amount ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + req.amount ∧
    sacBalOf req.tokenId next.state.store addrs.controllerId =
      sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_supply".toUTF8], StellarAsset.intValue req.amount, false, true⟩] := by
  unfold controllerSupplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hPos, hFlow⟩ := result_bind_ok hFlow
  have hAmtPos : 0 < req.amount := of_decide_eq_true (requireCond_eq_ok hPos)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  obtain ⟨_, h3Slot, h3Tok, _⟩ := invokeWriteEmit_spec h3
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h4 h5
  have hSum2 := sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]) h2
  have hEff2 := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  refine ⟨hAmtPos, rfl, rfl, ?_, ?_, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_, hTailEv⟩
  · rw [sumBalances_congr fun p _ => hTailBal req.tokenId hTok.2.1 p,
      sumBalances_congr fun p _ => h3Tok req.tokenId hTok.1 p, hSum2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [hTailBal req.tokenId hTok.2.1 addrs.poolId, h3Tok req.tokenId hTok.1 addrs.poolId, hEff2.2.1, requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.tokenId hTok.2.1 addrs.controllerId, h3Tok req.tokenId hTok.1 addrs.controllerId,
      hEff2.2.2 addrs.controllerId (dist_UC hDist).symm (dist_PC hDist).symm, requireAuth_preserves_sacBal h1]
  · rw [hTailSlot slot hNonCtrl, h3Slot slot hNonPool,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 2.2–2.3 Controller Withdraw & Borrow Flows (with HF/LTV Post-Check Rollback) -/

private def poolOutControllerFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (guard : Bool) (accountId hubId : Nat) (tokenId recipient : Auth.ContractId)
    (amount : Int) (poolFunc poolTopic ctrlTopic : String)
    (nextMarket : PoolMarketState) (nextAccount : AccountPositionState) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond guard
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId poolFunc [StellarAsset.intValue amount]
    tokenId (.contract addrs.poolId) (.contract recipient) amount
    poolMarketCodec ⟨hubId, tokenId⟩ nextMarket poolTopic (StellarAsset.intValue amount)
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec accountId nextAccount
  let e4 ← emitEventOn e3 addrs.controllerId [.symbol ctrlTopic.toUTF8] (StellarAsset.intValue amount)
  ok ((nextMarket, nextAccount), e4)

private theorem poolOutControllerFlow_unhealthy_rollback {α : Type}
    (addrs : ProtocolAddrs) (caller : StellarAsset.Address) (env : EnvState) (arg : α)
    (guard : α → Bool) (accountId hubId : α → Nat) (tokenId recipient : α → Auth.ContractId)
    (amount : α → Int) (poolFunc poolTopic ctrlTopic : String)
    (nextMarket : α → PoolMarketState) (nextAccount : α → AccountPositionState)
    (hUnhealthy : (nextAccount arg).isHealthyLtv = false) :
    HostBridge.runAtomic (fun e a => poolOutControllerFlow addrs caller e (guard a) (accountId a) (hubId a)
      (tokenId a) (recipient a) (amount a) poolFunc poolTopic ctrlTopic (nextMarket a) (nextAccount a))
      env arg = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold poolOutControllerFlow; step_auth; step_cond; step_twe; simp [hUnhealthy]

private theorem poolOutControllerFlow_spec {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {env next : EnvState} {guard : Bool} {accountId hubId : Nat} {tokenId recipient : Auth.ContractId}
    {amount : Int} {poolFunc poolTopic ctrlTopic : String}
    {nextMarket : PoolMarketState} {nextAccount : AccountPositionState}
    {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs tokenId) (hRecIn : recipient ∈ addrs.fiveParties)
    (hFlow : poolOutControllerFlow addrs caller env guard accountId hubId tokenId recipient
      amount poolFunc poolTopic ctrlTopic nextMarket nextAccount = ok ((mOut, aOut), next)) :
    guard = true ∧ mOut = nextMarket ∧ aOut = nextAccount ∧ nextAccount.isHealthyLtv = true ∧
    sumBalances tokenId next.state.store addrs.fiveParties = sumBalances tokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨hubId, tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue amount, false, true⟩] := by
  unfold poolOutControllerFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hGuard, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hHealthy, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h3 h4
  refine ⟨requireCond_eq_ok hGuard, rfl, rfl, requireCond_eq_ok hHealthy, ?_,
    fun slot hNT hNonSac hNonPool hNonCtrl => ?_, hTailEv⟩
  · rw [sumBalances_congr fun p _ => hTailBal tokenId hTok.2.1 p,
      h2Sum addrs.fiveParties (addrs.fiveParties_nodup hDist) (by simp [ProtocolAddrs.fiveParties]) hRecIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 tokenId p]
  · rw [hTailSlot slot hNonCtrl, h2Slot slot hNT hNonSac hNonPool, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

structure WithdrawRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

def controllerWithdrawFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : WithdrawRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) :=
  poolOutControllerFlow addrs caller env
    (decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash))
    req.accountId req.hubId req.tokenId req.recipient req.amount "withdraw" "pool_withdraw" "ctrl_withdraw"
    { req.market with cash := req.market.cash - req.amount, totalSupplied := req.market.totalSupplied - req.amount }
    { req.account with collateral := req.account.collateral - req.amount }

theorem controllerWithdrawFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : WithdrawRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerWithdrawFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  unfold controllerWithdrawFlow poolOutControllerFlow
  exact HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

/-- A post-withdrawal HF/LTV solvency violation panics and atomically rolls back via `runAtomic`. -/
theorem controllerWithdrawFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : WithdrawRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral - req.amount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (controllerWithdrawFlow addrs caller) env req = (.fail .panic, env) :=
  poolOutControllerFlow_unhealthy_rollback addrs caller env req _ _ _ _ _ _ _ _ _ _ _ hUnhealthy

theorem controllerWithdrawFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : WithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId) (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hFlow : controllerWithdrawFlow addrs caller env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash ∧
    aOut.isHealthyLtv = true ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_withdraw".toUTF8], StellarAsset.intValue req.amount, false, true⟩] := by
  obtain ⟨hGuard, _, rfl, hH, hSum, hIso, hEv⟩ := poolOutControllerFlow_spec hDist hTok hRecIn hFlow
  have ⟨h1, h2, h3⟩ := of_decide_eq_true hGuard; exact ⟨h1, h2, h3, hH, hSum, hIso, hEv⟩

structure BorrowRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

def controllerBorrowFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : BorrowRequest) :
    Result ((PoolMarketState × AccountPositionState) × EnvState) :=
  poolOutControllerFlow addrs caller env
    (decide (0 < req.amount ∧ req.amount ≤ req.market.cash))
    req.accountId req.hubId req.tokenId req.recipient req.amount "borrow" "pool_borrow" "ctrl_borrow"
    { req.market with cash := req.market.cash - req.amount, totalBorrowed := req.market.totalBorrowed + req.amount }
    { req.account with debt := req.account.debt + req.amount }

theorem controllerBorrowFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : BorrowRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerBorrowFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  unfold controllerBorrowFlow poolOutControllerFlow
  exact HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem controllerBorrowFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : BorrowRequest)
    (hUnhealthy : ({ req.account with debt := req.account.debt + req.amount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (controllerBorrowFlow addrs caller) env req = (.fail .panic, env) :=
  poolOutControllerFlow_unhealthy_rollback addrs caller env req _ _ _ _ _ _ _ _ _ _ _ hUnhealthy

theorem controllerBorrowFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : BorrowRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId) (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hFlow : controllerBorrowFlow addrs caller env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ req.amount ≤ req.market.cash ∧ aOut.isHealthyLtv = true ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_borrow".toUTF8], StellarAsset.intValue req.amount, false, true⟩] := by
  obtain ⟨hGuard, _, rfl, hH, hSum, hIso, hEv⟩ := poolOutControllerFlow_spec hDist hTok hRecIn hFlow
  have ⟨h1, h2⟩ := of_decide_eq_true hGuard; exact ⟨h1, h2, hH, hSum, hIso, hEv⟩

/-! ### 2.4 Controller Repay Flow (with Exact Overpayment Refund) -/

structure RepayRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amountOffered : Int
  market : PoolMarketState
  account : AccountPositionState

def controllerRepayFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : RepayRequest) :
    Result ((PoolMarketState × AccountPositionState × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.amountOffered ∧ 0 < req.account.debt))
  let netRepay := min req.amountOffered req.account.debt
  let overpayment := req.amountOffered - netRepay
  let e2 ← sacTransferOn e1 req.tokenId caller (.contract addrs.poolId) req.amountOffered
  let nextMarket : PoolMarketState :=
    { req.market with cash := req.market.cash + netRepay, totalBorrowed := req.market.totalBorrowed - netRepay }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "repay" [StellarAsset.intValue req.amountOffered]
    req.tokenId (.contract addrs.poolId) caller overpayment poolMarketCodec ⟨req.hubId, req.tokenId⟩
    nextMarket "pool_repay" (StellarAsset.intValue netRepay)
  let nextAccount : AccountPositionState := { req.account with debt := req.account.debt - netRepay }
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e5 ← emitEventOn e4 addrs.controllerId [.symbol "ctrl_repay".toUTF8] (StellarAsset.intValue netRepay)
  ok ((nextMarket, nextAccount, overpayment), e5)

theorem controllerRepayFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : RepayRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerRepayFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem controllerRepayFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : RepayRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (refund : Int)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerRepayFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut, refund), next)) :
    0 < req.amountOffered ∧ 0 ≤ refund ∧ (min req.amountOffered req.account.debt) + refund = req.amountOffered ∧ 0 ≤ aOut.debt ∧
    sumBalances req.tokenId next.state.store addrs.fiveParties =
      sumBalances req.tokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + min req.amountOffered req.account.debt ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_repay".toUTF8],
        StellarAsset.intValue (min req.amountOffered req.account.debt), false, true⟩] := by
  unfold controllerRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hBounds, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosOff, hPosDebt⟩ := of_decide_eq_true (requireCond_eq_ok hBounds)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist; have hDiffUP := dist_UP hDist
  obtain ⟨_, _, _, h3Diff, h3Sum, _, h3Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h3
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h4 h5
  have hSum2 := sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]) h2
  have hPool2 := (sacTransferOn_balance_effect h2).2.2 hDiffUP
  have hPool3 := (h3Diff hDiffUP.symm).1
  refine ⟨hPosOff, by omega, by omega, by dsimp only; omega, ?_, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_, hTailEv⟩
  · rw [sumBalances_congr fun p _ => hTailBal req.tokenId hTok.2.1 p,
      h3Sum addrs.fiveParties hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]),
      hSum2, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [hTailBal req.tokenId hTok.2.1 addrs.poolId, hPool3, hPool2.2.1, requireAuth_preserves_sacBal h1]; omega
  · rw [hTailSlot slot hNonCtrl, h3Slot slot hNT hNonSac hNonPool,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

theorem invokeTransferWriteEmit_writes_value {Key Value DecodeError : Type} {env next : EnvState}
    {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {tokenId : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {topic : String} {evData : RuntimeVal}
    (h : invokeTransferWriteEmit env calleeId func args tokenId sender dest amt
      codec key value topic evData = ok next) :
    SorobanLean.Host.Storage.valueAt next.state.store ⟨calleeId, .persistent, codec.encodeKey key⟩ =
      some (codec.encodeValue value) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ → next.state.store slot = env.state.store slot) := by
  unfold invokeTransferWriteEmit at h
  obtain ⟨⟨_, mid⟩, hInv, hRet⟩ := result_bind_ok h; simp only [ok.injEq] at hRet; subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  obtain ⟨⟨⟩, s1, hTr, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS3 : { s2 with events := Events.publish s2.events calleeId [.symbol topic.toUTF8] evData } = s3 := (Prod.mk.inj hEv).2
  have hCh : s3 = childSt := (Prod.mk.inj hPure).2; subst hCh; subst hS3
  obtain ⟨_, hSlot2⟩ := nestedStorageSet_elim hSet
  refine ⟨by change SorobanLean.Host.Storage.valueAt s2.store _ = _; exact nestedStorageSet_writes_value hSet,
    fun slot hNT hNonSac hNonKey => ?_⟩
  change s2.store slot = _; rw [hSlot2 slot hNonKey]; exact nestedSacTransfer_preserves_non_sac_slots hTr slot hNT hNonSac

/-! ### 2.5 Controller Liquidation Flow (WAD USD Health + Derived Seizure/Fee + Bad-Debt Socialization) -/

structure LiquidateRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  repayOffered : Int
  bonusBps : Int
  liqFeeBps : Int
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

def LiquidateRequest.netRepay (req : LiquidateRequest) : Int := min req.repayOffered req.account.debt
def LiquidateRequest.netRepayUsdWad (req : LiquidateRequest) : Int := assetUsdWad req.netRepay req.debtPriceWad req.debtDecimals
def LiquidateRequest.seizureBudgetUsdWad (req : LiquidateRequest) : Int := (req.netRepayUsdWad * (BPS + req.bonusBps) + BPS / 2) / BPS
def LiquidateRequest.baseSeized (req : LiquidateRequest) : Int := usdWadToAsset req.netRepayUsdWad req.colPriceWad req.colDecimals
def LiquidateRequest.seizedGross (req : LiquidateRequest) : Int := min req.account.collateral (usdWadToAsset req.seizureBudgetUsdWad req.colPriceWad req.colDecimals)
def LiquidateRequest.bonusSeized (req : LiquidateRequest) : Int := max 0 (req.seizedGross - req.baseSeized)
def LiquidateRequest.protocolFee (req : LiquidateRequest) : Int := min req.seizedGross (ceilDiv (req.bonusSeized * req.liqFeeBps) BPS)
def LiquidateRequest.seizedNet (req : LiquidateRequest) : Int := req.seizedGross - req.protocolFee

theorem LiquidateRequest.seizedGross_le_collateral (req : LiquidateRequest) : req.seizedGross ≤ req.account.collateral := Int.min_le_left _ _
theorem LiquidateRequest.bonusSeized_nonneg (req : LiquidateRequest) : 0 ≤ req.bonusSeized := Int.le_max_left _ _

theorem LiquidateRequest.protocolFee_bounds (req : LiquidateRequest) (hGross : 0 ≤ req.seizedGross) (hFee : 0 ≤ req.liqFeeBps) :
    0 ≤ req.protocolFee ∧ req.protocolFee ≤ req.seizedGross := by
  unfold LiquidateRequest.protocolFee ceilDiv BPS
  have hProd := Int.mul_nonneg req.bonusSeized_nonneg hFee
  exact ⟨Int.le_min.mpr ⟨hGross, Int.ediv_nonneg (by omega) (by decide)⟩, Int.min_le_left _ _⟩

theorem LiquidateRequest.seizedNet_add_protocolFee (req : LiquidateRequest) : req.seizedNet + req.protocolFee = req.seizedGross := by
  unfold LiquidateRequest.seizedNet; omega

theorem LiquidateRequest.protocolFee_zero_of_zero_bonus (req : LiquidateRequest) (hZero : req.bonusBps = 0) (hGross : 0 ≤ req.seizedGross) :
    req.bonusSeized = 0 ∧ req.protocolFee = 0 := by
  have hBudget : req.seizureBudgetUsdWad = req.netRepayUsdWad := by unfold LiquidateRequest.seizureBudgetUsdWad BPS; rw [hZero]; omega
  have hLeBase : req.seizedGross ≤ req.baseSeized := by unfold LiquidateRequest.seizedGross LiquidateRequest.baseSeized; rw [hBudget]; exact Int.min_le_right _ _
  have hBonus0 : req.bonusSeized = 0 := by unfold LiquidateRequest.bonusSeized; omega
  unfold LiquidateRequest.protocolFee ceilDiv BPS
  rw [hBonus0, Int.zero_mul, Int.zero_add, show ((10000 : Int) - 1) / 10000 = 0 by decide]; exact ⟨rfl, by omega⟩

theorem LiquidateRequest.protocolFee_zero_of_zero_feeBps (req : LiquidateRequest) (hZero : req.liqFeeBps = 0) (hGross : 0 ≤ req.seizedGross) :
    req.protocolFee = 0 := by
  unfold LiquidateRequest.protocolFee ceilDiv BPS
  rw [hZero, Int.mul_zero, Int.zero_add, show ((10000 : Int) - 1) / 10000 = 0 by decide]; omega

/-- Seizure and protocol fee are constructively determined by prices, decimals, repayment offer,
account balances, `bonusBps`, and `liqFeeBps` (no attacker-chosen seizure or fee inputs exist). -/
theorem LiquidateRequest.seizure_and_fee_determined_by_params (r1 r2 : LiquidateRequest)
    (hRepay : r1.repayOffered = r2.repayOffered)
    (hBonus : r1.bonusBps = r2.bonusBps)
    (hFeeBps : r1.liqFeeBps = r2.liqFeeBps)
    (hColP : r1.colPriceWad = r2.colPriceWad)
    (hDebtP : r1.debtPriceWad = r2.debtPriceWad)
    (hColD : r1.colDecimals = r2.colDecimals)
    (hDebtD : r1.debtDecimals = r2.debtDecimals)
    (hCol : r1.account.collateral = r2.account.collateral)
    (hDebt : r1.account.debt = r2.account.debt) :
    r1.netRepay = r2.netRepay ∧
    r1.seizedGross = r2.seizedGross ∧
    r1.bonusSeized = r2.bonusSeized ∧
    r1.protocolFee = r2.protocolFee ∧
    r1.seizedNet = r2.seizedNet := by
  have hNR : r1.netRepay = r2.netRepay := by unfold LiquidateRequest.netRepay; rw [hRepay, hDebt]
  have hNRU : r1.netRepayUsdWad = r2.netRepayUsdWad := by
    unfold LiquidateRequest.netRepayUsdWad; rw [hNR, hDebtP, hDebtD]
  have hBud : r1.seizureBudgetUsdWad = r2.seizureBudgetUsdWad := by
    unfold LiquidateRequest.seizureBudgetUsdWad; rw [hNRU, hBonus]
  have hBase : r1.baseSeized = r2.baseSeized := by
    unfold LiquidateRequest.baseSeized; rw [hNRU, hColP, hColD]
  have hGross : r1.seizedGross = r2.seizedGross := by
    unfold LiquidateRequest.seizedGross; rw [hCol, hBud, hColP, hColD]
  have hBon : r1.bonusSeized = r2.bonusSeized := by
    unfold LiquidateRequest.bonusSeized; rw [hGross, hBase]
  have hFee : r1.protocolFee = r2.protocolFee := by
    unfold LiquidateRequest.protocolFee; rw [hGross, hBon, hFeeBps]
  exact ⟨hNR, hGross, hBon, hFee, by unfold LiquidateRequest.seizedNet; rw [hGross, hFee]⟩

def controllerLiquidateFlow (addrs : ProtocolAddrs) (liquidator : StellarAsset.Address)
    (env : EnvState) (req : LiquidateRequest) :
    Result ((AccountPositionState × Int × Int × Bool) × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let () ← requireCond (!isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  let () ← requireCond (decide (0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  let () ← requireCond (decide (0 < req.repayOffered ∧ 0 < req.account.debt ∧ 0 ≤ req.account.collateral))
  let () ← requireCond (decide (0 ≤ req.bonusBps ∧
    (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧ 0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS))
  let netRepay := req.netRepay
  let excessRefund := req.repayOffered - netRepay
  let seizedGross := req.seizedGross
  let () ← requireCond (decide (0 < seizedGross))
  let protocolFee := req.protocolFee
  let seizedNet := req.seizedNet
  let () ← requireCond (decide (seizedNet ≤ req.colMarket.cash))
  let e2 ← sacTransferOn e1 req.debtTokenId liquidator (.contract addrs.poolId) req.repayOffered
  let debtMarket1 : PoolMarketState :=
    { req.debtMarket with cash := req.debtMarket.cash + netRepay, totalBorrowed := req.debtMarket.totalBorrowed - netRepay }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "liq_repay" [StellarAsset.intValue req.repayOffered]
    req.debtTokenId (.contract addrs.poolId) liquidator excessRefund
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket1 "pool_liq_repay" (StellarAsset.intValue netRepay)
  let colMarket1 : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash - seizedNet, totalSupplied := req.colMarket.totalSupplied - seizedGross,
      revenue := req.colMarket.revenue + protocolFee }
  let e4 ← invokeTransferWriteEmit e3 addrs.poolId "liq_seize" [StellarAsset.intValue seizedGross]
    req.colTokenId (.contract addrs.poolId) liquidator seizedNet
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1 "pool_liq_seize" (StellarAsset.intValue seizedNet)
  let remDebt := req.account.debt - netRepay
  let remCol := req.account.collateral - seizedGross
  let remColUsdWad := assetUsdWad remCol req.colPriceWad req.colDecimals
  let remDebtUsdWad := assetUsdWad remDebt req.debtPriceWad req.debtDecimals
  let socialized := decide (remDebt > 0 ∧ remDebtUsdWad > remColUsdWad ∧ remColUsdWad ≤ BAD_DEBT_USD_THRESHOLD)
  let (e5, finalDebt) ← if socialized then
      let debtMarket2 : PoolMarketState := { debtMarket1 with totalBorrowed := debtMarket1.totalBorrowed - remDebt }
      let e5' ← invokeWriteEmit e4 addrs.poolId "seize_bad_debt" [StellarAsset.intValue remDebt]
        poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket2 "pool_bad_debt" (StellarAsset.intValue remDebt)
      ok (e5', (0 : Int))
    else ok (e4, remDebt)
  let nextAccount : AccountPositionState := { req.account with collateral := remCol, debt := finalDebt }
  let e6 ← storageSetOn e5 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e7 ← emitEventOn e6 addrs.controllerId [.symbol "ctrl_liquidate".toUTF8] (StellarAsset.intValue netRepay)
  ok ((nextAccount, excessRefund, seizedNet, socialized), e7)

theorem controllerLiquidateFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (liquidator : SourceAccountAuth.Account) (env : EnvState) (req : LiquidateRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs (.account liquidator)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back liquidator env req _ noSigned nonempty wrong

/-- A WAD USD healthy account (`isHealthyUsdWad = true`) cannot be liquidated. -/
theorem controllerLiquidateFlow_healthy_rejected_rollback (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env : EnvState) (req : LiquidateRequest)
    (hHealthy : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs liquidator) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold controllerLiquidateFlow; step_auth; simp [hHealthy]

/-- A liquidation bonus exceeding `max_bonus_for_threshold` (`ltBps * (BPS + bonusBps) > BPS * BPS`) rolls back. -/
theorem controllerLiquidateFlow_excess_bonus_rejected_rollback (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env : EnvState) (req : LiquidateRequest)
    (hExcess : BPS * BPS < (req.account.ltBps : Int) * (BPS + req.bonusBps)) :
    HostBridge.runAtomic (controllerLiquidateFlow addrs liquidator) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerLiquidateFlow; step_auth; step_cond; step_cond; step_cond
  have hFalse : decide (0 ≤ req.bonusBps ∧ (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧
      0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS) = false := by simp only [decide_eq_false_iff_not]; omega
  simp [hFalse]

/-- `controllerLiquidateFlow` never socializes debt when post-liquidation `remDebtUsdWad ≤ remColUsdWad`. -/
theorem controllerLiquidateFlow_solvent_never_socializes (addrs : ProtocolAddrs)
    (liquidator : StellarAsset.Address) (env next : EnvState) (req : LiquidateRequest)
    (aOut : AccountPositionState) (excess seizedNet : Int) (socialized : Bool)
    (hFlow : controllerLiquidateFlow addrs liquidator env req = ok ((aOut, excess, seizedNet, socialized), next))
    (hSolvent : assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals ≤
      assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) :
    socialized = false ∧ aOut.debt = req.account.debt - req.netRepay := by
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNotSoc : decide (req.account.debt - req.netRepay > 0 ∧
      assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals >
        assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ∧
      assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD) = false := by
    simp only [decide_eq_false_iff_not, not_and]; intro _ hGt; omega
  simp only [hNotSoc, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5
  obtain ⟨_, rfl⟩ := h5; exact ⟨hNotSoc, rfl⟩

theorem controllerLiquidateFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : LiquidateRequest)
    (aOut : AccountPositionState) (excess seizedNet : Int) (socialized : Bool)
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId) (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hFlow : controllerLiquidateFlow addrs (.contract addrs.userId) env req = ok ((aOut, excess, seizedNet, socialized), next)) :
    isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false ∧
    0 < req.colPriceWad ∧ 0 < req.debtPriceWad ∧ 0 ≤ req.bonusBps ∧
    (req.account.ltBps : Int) * (BPS + req.bonusBps) ≤ BPS * BPS ∧ 0 ≤ req.liqFeeBps ∧ req.liqFeeBps ≤ BPS ∧
    0 < req.seizedGross ∧ req.seizedGross ≤ req.account.collateral ∧ 0 ≤ req.protocolFee ∧ req.protocolFee ≤ req.seizedGross ∧
    (req.bonusBps = 0 → req.protocolFee = 0) ∧ (req.liqFeeBps = 0 → req.protocolFee = 0) ∧
    seizedNet = req.seizedGross - req.protocolFee ∧ seizedNet + req.protocolFee = req.seizedGross ∧
    0 ≤ excess ∧ 0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧
    (socialized = true → aOut.debt = 0 ∧
      isSocializableBadDebt (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = true) ∧
    (socialized = false → aOut.debt = req.account.debt - req.netRepay) ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties = sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties = sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "ctrl_liquidate".toUTF8], StellarAsset.intValue req.netRepay, false, true⟩] := by
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hUnh, hFlow⟩ := result_bind_ok hFlow
  have hHF : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false := by
    have h := requireCond_eq_ok hUnh
    cases hh : isHealthyUsdWad req.account.collateral req.account.debt req.account.ltBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals <;> simp_all
  obtain ⟨⟨⟩, hPrc, hFlow⟩ := result_bind_ok hFlow
  have ⟨hColPrcPos, hDebtPrcPos⟩ := of_decide_eq_true (requireCond_eq_ok hPrc)
  obtain ⟨⟨⟩, hB1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPosOff, hPosDebt, hNonnegCol⟩ := of_decide_eq_true (requireCond_eq_ok hB1)
  obtain ⟨⟨⟩, hB2, hFlow⟩ := result_bind_ok hFlow
  have ⟨hBonusNonneg, hBonusMax, hFeeNonneg, hFeeLeBps⟩ := of_decide_eq_true (requireCond_eq_ok hB2)
  obtain ⟨⟨⟩, hB3, hFlow⟩ := result_bind_ok hFlow
  have hPosSz : 0 < req.seizedGross := of_decide_eq_true (requireCond_eq_ok hB3)
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hLeCol := req.seizedGross_le_collateral
  have ⟨hProtNonneg, hProtLeGross⟩ := req.protocolFee_bounds (by omega) hFeeNonneg
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨_, _, _, _, h3Sum, h3Other, h3Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, _, _, _, h4Sum, h4Other, h4Slot, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h4
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h6 h7
  set socCond := decide (req.account.debt - req.netRepay > 0 ∧
    assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals >
      assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ∧
    assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD)
  have h5Spec :
      (∀ tok, tok ≠ addrs.poolId → ∀ p, sacBalOf tok e5.state.store p = sacBalOf tok e4.state.store p) ∧
      (∀ slot, slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
        e5.state.store slot = e4.state.store slot) ∧ 0 ≤ finalDebt ∧
      (socCond = true → finalDebt = 0 ∧
        isSocializableBadDebt (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
          (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = true) ∧
      (socCond = false → finalDebt = req.account.debt - req.netRepay) := by
    by_cases hSoc : socCond = true
    · simp only [hSoc, ↓reduceIte] at h5
      obtain ⟨e5', hW, hOk⟩ := result_bind_ok h5
      simp only [ok.injEq, Prod.mk.injEq] at hOk; obtain ⟨rfl, rfl⟩ := hOk
      obtain ⟨_, hWSlot, hWTok, _⟩ := invokeWriteEmit_spec hW
      have hSocParts := of_decide_eq_true hSoc
      exact ⟨hWTok, hWSlot, by omega, fun _ => ⟨rfl, by unfold isSocializableBadDebt; exact decide_eq_true ⟨hSocParts.2.1, hSocParts.2.2⟩⟩,
        fun hF => by rw [hSoc] at hF; cases hF⟩
    · have hSocFalse : socCond = false := Bool.eq_false_iff.mpr hSoc
      simp only [hSocFalse, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5; obtain ⟨rfl, rfl⟩ := h5
      exact ⟨fun _ _ _ => rfl, fun _ _ => rfl, by unfold LiquidateRequest.netRepay; omega, fun hc => absurd hc hSoc, fun _ => rfl⟩
  have hDebtSum : sumBalances req.debtTokenId e7.state.store addrs.fiveParties = sumBalances req.debtTokenId env.state.store addrs.fiveParties := by
    rw [sumBalances_congr fun p _ => hTailBal req.debtTokenId hDebtTok.2.1 p,
      sumBalances_congr fun p _ => h5Spec.1 req.debtTokenId hDebtTok.1 p,
      sumBalances_congr fun p _ => h4Other req.debtTokenId hTokDiff hDebtTok.1 p,
      h3Sum addrs.fiveParties hNodup5 hP5 hU5, sacTransferOn_conserves_sum hNodup5 hU5 hP5 h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  have hColSum : sumBalances req.colTokenId e7.state.store addrs.fiveParties = sumBalances req.colTokenId env.state.store addrs.fiveParties := by
    rw [sumBalances_congr fun p _ => hTailBal req.colTokenId hColTok.2.1 p,
      sumBalances_congr fun p _ => h5Spec.1 req.colTokenId hColTok.1 p,
      h4Sum addrs.fiveParties hNodup5 hP5 hU5,
      sumBalances_congr fun p _ => h3Other req.colTokenId hTokDiff.symm hColTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokDiff.symm h2,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  refine ⟨hHF, hColPrcPos, hDebtPrcPos, hBonusNonneg, hBonusMax, hFeeNonneg, hFeeLeBps, hPosSz, hLeCol, hProtNonneg, hProtLeGross,
    fun hZ => (req.protocolFee_zero_of_zero_bonus hZ (by omega)).2, fun hZ => req.protocolFee_zero_of_zero_feeBps hZ (by omega),
    rfl, req.seizedNet_add_protocolFee, by unfold LiquidateRequest.netRepay; omega, by dsimp only; omega, h5Spec.2.2.1,
    h5Spec.2.2.2.1, h5Spec.2.2.2.2, hDebtSum, hColSum, fun slot hNT hND hNC hNP1 hNP2 hNCtrl => ?_, hTailEv⟩
  rw [hTailSlot slot hNCtrl, h5Spec.2.1 slot hNP1, h4Slot slot hNT hNC hNP2,
    h3Slot slot hNT hND hNP1, sacTransferOn_preserves_non_sac_slots h2 slot hNT hND,
    HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 2.6 Cross-Contract Reentrancy Blocking & Child Rollback (`inSuccessfulCall = false`) -/

/-- `Controller → Pool → Controller` reentrancy is blocked under `.prohibited` reentry mode. -/
theorem controller_pool_controller_reentry_blocked
    (addrs : ProtocolAddrs) (state : LedgerState.State)
    (ctrlFrame : Auth.Invocation RuntimeVal) (rest : List (Auth.Invocation RuntimeVal))
    (ctrlFunc poolFunc : String) (ctrlArgs poolArgs : List RuntimeVal)
    (mutatePool : LedgerState.State → LedgerState.State)
    (hDist : addrs.Distinct) (activeCtrl : state.activeFrames = ctrlFrame :: rest)
    (isCallCtrl : ctrlFrame.isContractCall = true) (isCallPool : poolFunc ≠ Auth.creationFrameMarker)
    (idCtrl : ctrlFrame.contract = addrs.controllerId)
    (noPool : LedgerState.reentryDistance (ctrlFrame :: rest) addrs.poolId = none)
    (preservesFrames : ∀ s, (mutatePool s).activeFrames = s.activeFrames)
    (eventsPool : ∀ s, ∃ childEvs, (mutatePool s).events = ⟨s.events.toList ++ childEvs⟩) :
    let poolBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun s =>
      LedgerState.call .prohibited addrs.controllerId ctrlFunc ctrlArgs (pure .void) (mutatePool s)
    let (res, rolledBack) := LedgerState.call .prohibited addrs.poolId poolFunc poolArgs poolBody state
    res = .error (.hostError 2 6) ∧ rolledBack.store = state.store ∧ rolledBack.contractTtl = state.contractTtl ∧
      rolledBack.classic = state.classic ∧
      Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents state.events := by
  have h := LedgerState.reentry_A_B_A_prohibited_rollback state addrs.controllerId addrs.poolId
    ctrlFrame rest ctrlFunc poolFunc ctrlArgs poolArgs mutatePool activeCtrl isCallCtrl isCallPool
    idCtrl (dist_PC hDist) noPool preservesFrames eventsPool
  exact ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.1, h.2.2.2.2.2.2⟩

/-- `Pool → Receiver → Pool` flash-loan callback reentrancy is blocked under `.prohibited` reentry mode. -/
theorem pool_receiver_pool_reentry_blocked
    (poolId receiverId : Auth.ContractId) (state : LedgerState.State)
    (poolFrame : Auth.Invocation RuntimeVal) (rest : List (Auth.Invocation RuntimeVal))
    (poolFunc recvFunc : String) (poolArgs recvArgs : List RuntimeVal)
    (mutateRecv : LedgerState.State → LedgerState.State)
    (hDistinct : receiverId ≠ poolId) (activePool : state.activeFrames = poolFrame :: rest)
    (isCallPool : poolFrame.isContractCall = true) (isCallRecv : recvFunc ≠ Auth.creationFrameMarker)
    (idPool : poolFrame.contract = poolId)
    (noRecv : LedgerState.reentryDistance (poolFrame :: rest) receiverId = none)
    (preservesFrames : ∀ s, (mutateRecv s).activeFrames = s.activeFrames)
    (eventsRecv : ∀ s, ∃ childEvs, (mutateRecv s).events = ⟨s.events.toList ++ childEvs⟩) :
    let recvBody : ExceptT HostError (StateM LedgerState.State) RuntimeVal := fun s =>
      LedgerState.call .prohibited poolId poolFunc poolArgs (pure .void) (mutateRecv s)
    let (res, rolledBack) := LedgerState.call .prohibited receiverId recvFunc recvArgs recvBody state
    res = .error (.hostError 2 6) ∧ rolledBack.store = state.store ∧ rolledBack.contractTtl = state.contractTtl ∧
      rolledBack.classic = state.classic ∧
      Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents state.events := by
  have h := LedgerState.reentry_A_B_A_prohibited_rollback state poolId receiverId
    poolFrame rest poolFunc recvFunc poolArgs recvArgs mutateRecv activePool isCallPool isCallRecv
    idPool hDistinct noRecv preservesFrames eventsRecv
  exact ⟨h.1, h.2.1, h.2.2.1, h.2.2.2.1, h.2.2.2.2.2.2⟩

/-- `HostBridge.tryInvokeContract` recovers a child `contractError` while rolling back child state. -/
theorem tryInvoke_child_error_recovers_and_marks_events_failed
    (env : EnvState) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    (code : UInt32) (failedState : LedgerState.State) (childEvs : List Events.ContractEvent)
    (allowed : LedgerState.checkReentry .prohibited env.state.activeFrames calleeId = .ok ())
    (bodyFails : body.run (LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state) = (.error (.contractError code), failedState))
    (failedEvents : failedState.events = ⟨env.state.events.toList ++ childEvs⟩) :
    let rolledBack := LedgerState.rollbackChild env.state failedState
    HostBridge.tryInvokeContract env calleeId func args body = ok (.error (.contract code), { env with state := rolledBack }) ∧
    rolledBack.store = env.state.store ∧
    rolledBack.events.toList = env.state.events.toList ++ childEvs.map (fun ev => { ev with inSuccessfulCall := false }) ∧
    Events.Buffer.contractEvents rolledBack.events = Events.Buffer.contractEvents env.state.events := by
  have hCall : LedgerState.call .prohibited calleeId func args body env.state =
      (.error (.contractError code), LedgerState.rollbackChild env.state failedState) := by simp [LedgerState.call, allowed, bodyFails]
  have hTry := HostBridge.tryInvokeContract_recovers_contractError env calleeId func args body code _ hCall
  have hEvRoll : (LedgerState.rollbackChild env.state failedState).events.toList =
      env.state.events.toList ++ childEvs.map (fun ev => { ev with inSuccessfulCall := false }) := by
    simp only [LedgerState.rollbackChild, failedEvents]; rw [← show env.state.events.toList.length = env.state.events.size by simp]
    exact Events.Buffer.rollback_append env.state.events.toList childEvs
  have hContractEvs : Events.Buffer.contractEvents (LedgerState.rollbackChild env.state failedState).events =
      Events.Buffer.contractEvents env.state.events := by
    simp only [LedgerState.rollbackChild, failedEvents]; rw [← show env.state.events.toList.length = env.state.events.size by simp]
    exact (Events.Buffer.contractEvents_rollback_append env.state.events.toList childEvs).trans (by cases env.state.events; rfl)
  exact ⟨hTry, rfl, hEvRoll, hContractEvs⟩

end ControllerPoolFlows

/-! ## 3. Mock Swap-Aggregator & All Protocol Strategies -/

section Strategies

/-! ### 3.1 Mock Swap-Aggregator (`contracts/swap-aggregator/src/{lib,fees,math}.rs` + `execute/mod.rs`) -/

/-- Exact floor-rounded swap protocol fee matching `contracts/swap-aggregator/src/fees.rs:150`:
`amount_in * fee_bps / BPS`. -/
def swapFeeAmount (amountIn : Int) (feeBps : Nat) : Int :=
  (amountIn * (feeBps : Int)) / BPS

theorem swapFeeAmount_bounds {amountIn : Int} {feeBps : Nat}
    (hNonneg : 0 ≤ amountIn) (hCap : feeBps ≤ SWAP_FEE_CAP) :
    0 ≤ swapFeeAmount amountIn feeBps ∧ swapFeeAmount amountIn feeBps ≤ amountIn := by
  unfold swapFeeAmount BPS SWAP_FEE_CAP at *
  have hBps : (0 : Int) ≤ (feeBps : Int) ∧ (feeBps : Int) ≤ 1000 := by omega
  have hProdNonneg : 0 ≤ amountIn * (feeBps : Int) := Int.mul_nonneg hNonneg hBps.1
  have hProdLe : amountIn * (feeBps : Int) ≤ amountIn * 10000 :=
    Int.mul_le_mul_of_nonneg_left (by omega) hNonneg
  refine ⟨Int.ediv_nonneg hProdNonneg (by decide), ?_⟩
  have hDiv := Int.ediv_le_ediv (by decide : (0 : Int) < 10000) hProdLe
  have hSimp : amountIn * 10000 / 10000 = amountIn := Int.mul_ediv_cancel amountIn (by decide)
  omega

theorem swapFeeAmount_isFloor {amountIn : Int} {feeBps : Nat} :
    FixedPoint.Spec.IsFloor (amountIn * (feeBps : Int)) BPS (swapFeeAmount amountIn feeBps) := by
  unfold FixedPoint.Spec.IsFloor swapFeeAmount BPS
  rw [ite_eq_left (by decide)]
  omega

structure SwapRequest where
  trader : Auth.ContractId
  recipient : Auth.ContractId
  tokenIn : Auth.ContractId
  tokenOut : Auth.ContractId
  amountIn : Int
  minOut : Int
  amountOut : Int
  feeBps : Nat
  prevFeeAccrued : Int

def SWAP_SLIPPAGE_ERR : UInt32 := 1001

def mockSwapAggregatorBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : SwapRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
  let fee := swapFeeAmount req.amountIn req.feeBps
  nestedSacTransfer baseCtx req.tokenIn (.contract req.trader) (.contract addrs.swapAggregatorId) req.amountIn
  nestedSacTransfer baseCtx req.tokenIn (.contract addrs.swapAggregatorId) (.contract addrs.feeRecipientId) fee
  nestedStorageSet baseCtx addrs.swapAggregatorId swapFeeCodec req.tokenIn (req.prevFeeAccrued + fee)
  let () ← (if req.amountOut < req.minOut then throw (.contractError SWAP_SLIPPAGE_ERR) else pure ())
  nestedSacTransfer baseCtx req.tokenOut (.contract addrs.swapAggregatorId) (.contract req.recipient) req.amountOut
  nestedEmitEvent addrs.swapAggregatorId [.symbol "swap".toUTF8] (StellarAsset.intValue req.amountOut)
  pure (StellarAsset.intValue req.amountOut)

def mockSwapAggregatorExecute (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    Result ((Int × Int) × EnvState) := do
  let () ← requireCond (decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut))
  let res ← HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
    [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut] (mockSwapAggregatorBody addrs env.ctx req)
  ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), res.2)

theorem okOrPanic_mockSwapAggregator_exact (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    (∃ e, mockSwapAggregatorExecute addrs env req = ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), e)) ∨
    mockSwapAggregatorExecute addrs env req = fail .panic := by
  unfold mockSwapAggregatorExecute
  by_cases hB : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) = true
  · simp only [hB, requireCond_true, bind_ok]
    rcases okOrPanic_invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut] (mockSwapAggregatorBody addrs env.ctx req) with ⟨r, hInv⟩ | hInv
    · exact Or.inl ⟨r.2, by simp [hInv]⟩
    · exact Or.inr (by simp [hInv])
  · exact Or.inr (by simp [Bool.eq_false_iff.mpr hB])

/-- When `amountOut < minOut`, `mockSwapAggregatorBody` throws `.contractError 1001` and rolls back. -/
theorem mockSwapAggregatorExecute_slippage_fails (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    mockSwapAggregatorExecute addrs env req = .fail .panic := by
  unfold mockSwapAggregatorExecute
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  have hInvFail : HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]
      (mockSwapAggregatorBody addrs env.ctx req) = .fail .panic := by
    unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call; dsimp only
    cases hRe : LedgerState.checkReentry .prohibited env.state.activeFrames addrs.swapAggregatorId with
    | error => simp [Except.map]
    | ok u =>
      cases u; dsimp only
      cases hRun : (mockSwapAggregatorBody addrs env.ctx req).run
          (LedgerState.pushAuthFrame ⟨addrs.swapAggregatorId, "execute_strategy",
            [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]⟩ env.state) with
      | mk res childSt =>
        cases res with
        | error => simp [Except.map]
        | ok _ =>
          exfalso; unfold mockSwapAggregatorBody at hRun
          obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun
          obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, _, hThrow, _⟩ := exceptState_bind_ok hRun
          rw [ite_eq_left hSlip] at hThrow
          dsimp only [throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk, Pure.pure, StateT.pure] at hThrow
          cases (Prod.mk.inj hThrow).1
  simp [hInvFail]

theorem mockSwapAggregator_slippage_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (mockSwapAggregatorExecute_slippage_fails addrs env req hSlip)

theorem mockSwapAggregator_fee_cap_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hOver : req.feeBps > SWAP_FEE_CAP) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hFalse : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut) = false := by simp; omega
  simp [mockSwapAggregatorExecute, hFalse]

theorem mockSwapAggregator_conservation_and_bounds (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SwapRequest) (fee outAmt : Int)
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs req.tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs req.tokenOut)
    (hTrIn : req.trader ∈ addrs.fiveParties) (hRecIn : req.recipient ∈ addrs.fiveParties)
    (hExec : mockSwapAggregatorExecute addrs env req = ok ((fee, outAmt), next)) :
    0 < req.amountIn ∧ 0 < req.minOut ∧ req.minOut ≤ outAmt ∧ outAmt = req.amountOut ∧
    fee = swapFeeAmount req.amountIn req.feeBps ∧ 0 ≤ fee ∧ fee ≤ req.amountIn ∧ next.ctx = env.ctx ∧
    sumBalances req.tokenIn next.state.store addrs.fiveParties = sumBalances req.tokenIn env.state.store addrs.fiveParties ∧
    sumBalances req.tokenOut next.state.store addrs.fiveParties = sumBalances req.tokenOut env.state.store addrs.fiveParties ∧
    (req.tokenIn ≠ req.tokenOut → req.trader ≠ addrs.swapAggregatorId →
      req.trader ≠ addrs.feeRecipientId → req.recipient ≠ addrs.swapAggregatorId →
      sacBalOf req.tokenIn next.state.store req.trader = sacBalOf req.tokenIn env.state.store req.trader - req.amountIn ∧
      sacBalOf req.tokenIn next.state.store addrs.feeRecipientId = sacBalOf req.tokenIn env.state.store addrs.feeRecipientId + fee ∧
      sacBalOf req.tokenOut next.state.store req.recipient = sacBalOf req.tokenOut env.state.store req.recipient + req.amountOut) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenIn, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.tokenOut, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.tokenIn⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.swapAggregatorId, [.symbol "swap".toUTF8], StellarAsset.intValue req.amountOut, false, true⟩] := by
  unfold mockSwapAggregatorExecute at hExec
  obtain ⟨⟨⟩, hCond, hExec⟩ := result_bind_ok hExec
  have ⟨hPosIn, hPosMin, hCap, hNonnegOut⟩ := of_decide_eq_true (requireCond_eq_ok hCond)
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  unfold mockSwapAggregatorBody at hRun
  obtain ⟨⟨⟩, s1, hT1, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, s2, hT2, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hSet, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, s4, hSlipCheck, hRun⟩ := exceptState_bind_ok hRun
  have hSlipOk : ¬ req.amountOut < req.minOut := fun hLt => by
    simp only [hLt, ↓reduceIte, throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk] at hSlipCheck
    cases (Prod.mk.inj hSlipCheck).1
  have hS4Eq : s3 = s4 := by simp only [hSlipOk, ↓reduceIte, Pure.pure, ExceptT.pure, ExceptT.run] at hSlipCheck; exact (Prod.mk.inj hSlipCheck).2
  subst hS4Eq
  obtain ⟨⟨⟩, s5, hT3, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, s6, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS6 : { s5 with events := (Events.publish s5.events addrs.swapAggregatorId [.symbol "swap".toUTF8]
      (StellarAsset.intValue req.amountOut)) } = s6 := (Prod.mk.inj hEv).2
  have hCh : s6 = childSt := (Prod.mk.inj hPure).2; subst hCh; subst hS6
  obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
  have hFeeBnd := swapFeeAmount_bounds (amountIn := req.amountIn) (by omega) hCap
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hSw5 : addrs.swapAggregatorId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hFr5 : addrs.feeRecipientId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hSwNeFr := dist_SwFr hDist
  have hSetPres : ∀ tok, tok ≠ addrs.swapAggregatorId → ∀ p, sacBalOf tok s3.store p = sacBalOf tok s2.store p := fun tok hNe p =>
    sacBalOf_eq_of_slot_eq (hSetSlot _ fun hEq => hNe (congrArg SorobanLean.Host.Storage.Slot.contract hEq))
  have hSumTokIn : sumBalances req.tokenIn s5.store addrs.fiveParties = sumBalances req.tokenIn env.state.store addrs.fiveParties := by
    have hStep3 : sumBalances req.tokenIn s5.store addrs.fiveParties = sumBalances req.tokenIn s3.store addrs.fiveParties := by
      by_cases hSameTok : req.tokenIn = req.tokenOut
      · rw [hSameTok]; exact nestedSacTransfer_conserves_sum hNodup5 hSw5 hRecIn hT3
      · exact sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hSameTok hT3 p
    rw [hStep3, sumBalances_congr fun p _ => hSetPres req.tokenIn hTokIn.2.2.1 p,
      nestedSacTransfer_conserves_sum hNodup5 hSw5 hFr5 hT2]
    simpa [LedgerState.pushAuthFrame] using nestedSacTransfer_conserves_sum hNodup5 hTrIn hSw5 hT1
  have hSumTokOut : sumBalances req.tokenOut s5.store addrs.fiveParties = sumBalances req.tokenOut env.state.store addrs.fiveParties := by
    by_cases hSameTok : req.tokenIn = req.tokenOut
    · rw [← hSameTok]; exact hSumTokIn
    · rw [nestedSacTransfer_conserves_sum hNodup5 hSw5 hRecIn hT3,
        sumBalances_congr fun p _ => hSetPres req.tokenOut hTokOut.2.2.1 p,
        sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token (Ne.symm hSameTok) hT2 p]
      simpa [LedgerState.pushAuthFrame] using sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token (Ne.symm hSameTok) hT1 p
  refine ⟨hPosIn, hPosMin, by omega, rfl, rfl, hFeeBnd.1, hFeeBnd.2, rfl, hSumTokIn, hSumTokOut,
    fun hTokNe hTrNeSw hTrNeFr hRecNeSw => ?_, fun slot hNT hNIn hNOut hNFee => ?_, ⟨s5.events.toList, Events.publish_spec _ _ _ _⟩⟩
  · have hE1 := (nestedSacTransfer_balance_effect hT1).2.2 hTrNeSw
    have hE2 := (nestedSacTransfer_balance_effect hT2).2.2 hSwNeFr
    have hE3 := (nestedSacTransfer_balance_effect hT3).2.2 (Ne.symm hRecNeSw)
    refine ⟨?_, ?_, ?_⟩
    · change sacBalOf req.tokenIn s5.store req.trader = _
      rw [nestedSacTransfer_preserves_other_token hTokNe hT3 req.trader,
        hSetPres req.tokenIn hTokIn.2.2.1 req.trader, hE2.2.2 req.trader hTrNeSw hTrNeFr, hE1.1]; rfl
    · change sacBalOf req.tokenIn s5.store addrs.feeRecipientId = _
      rw [nestedSacTransfer_preserves_other_token hTokNe hT3 addrs.feeRecipientId,
        hSetPres req.tokenIn hTokIn.2.2.1 addrs.feeRecipientId,
        hE2.2.1, hE1.2.2 addrs.feeRecipientId (Ne.symm hTrNeFr) (Ne.symm hSwNeFr)]; rfl
    · change sacBalOf req.tokenOut s5.store req.recipient = _
      rw [hE3.2.1, hSetPres req.tokenOut hTokOut.2.2.1 req.recipient,
        nestedSacTransfer_preserves_other_token (Ne.symm hTokNe) hT2 req.recipient,
        nestedSacTransfer_preserves_other_token (Ne.symm hTokNe) hT1 req.recipient]; rfl
  · change s5.store slot = env.state.store slot
    rw [nestedSacTransfer_preserves_non_sac_slots hT3 slot hNT hNOut, hSetSlot slot hNFee,
      nestedSacTransfer_preserves_non_sac_slots hT2 slot hNT hNIn, nestedSacTransfer_preserves_non_sac_slots hT1 slot hNT hNIn]; rfl

private def swapLeg (addrs : ProtocolAddrs) (env : EnvState)
    (tokenIn tokenOut : Auth.ContractId) (amountIn minOut amountOut : Int)
    (feeBps : Nat) (prevFeeAccrued : Int) : Result ((Int × Int) × EnvState) := do
  let e1 ← addInvokerTransferGrant env tokenIn (.contract addrs.controllerId) (.contract addrs.swapAggregatorId) amountIn
  mockSwapAggregatorExecute addrs e1
    { trader := addrs.controllerId, recipient := addrs.controllerId, tokenIn, tokenOut, amountIn, minOut, amountOut, feeBps, prevFeeAccrued }

private theorem swapLeg_slippage_fails {addrs : ProtocolAddrs} {env : EnvState}
    {tokenIn tokenOut : Auth.ContractId} {amountIn minOut amountOut : Int}
    {feeBps : Nat} {prevFeeAccrued : Int} (hSlip : amountOut < minOut) :
    swapLeg addrs env tokenIn tokenOut amountIn minOut amountOut feeBps prevFeeAccrued = fail .panic := by
  unfold swapLeg; apply okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _)
  intro e1; exact mockSwapAggregatorExecute_slippage_fails addrs e1 _ hSlip

private theorem okOrPanic_swapLeg_exact (addrs : ProtocolAddrs) (env : EnvState)
    (tokenIn tokenOut : Auth.ContractId) (amountIn minOut amountOut : Int) (feeBps : Nat) (prevFeeAccrued : Int) :
    (∃ e, swapLeg addrs env tokenIn tokenOut amountIn minOut amountOut feeBps prevFeeAccrued =
      ok ((swapFeeAmount amountIn feeBps, amountOut), e)) ∨
    swapLeg addrs env tokenIn tokenOut amountIn minOut amountOut feeBps prevFeeAccrued = fail .panic := by
  unfold swapLeg
  rcases okOrPanic_addInvokerTransferGrant env tokenIn (.contract addrs.controllerId) (.contract addrs.swapAggregatorId) amountIn with ⟨e1, hG⟩ | hG
  · rw [hG, bind_ok]; exact okOrPanic_mockSwapAggregator_exact addrs e1 _
  · exact Or.inr (by simp [hG])

private theorem swapLeg_spec {addrs : ProtocolAddrs} {env next : EnvState}
    {tokenIn tokenOut : Auth.ContractId} {amountIn minOut amountOut : Int}
    {feeBps : Nat} {prevFeeAccrued swapFee outAmt : Int}
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs tokenOut) (hTokNe : tokenIn ≠ tokenOut)
    (hLeg : swapLeg addrs env tokenIn tokenOut amountIn minOut amountOut feeBps prevFeeAccrued = ok ((swapFee, outAmt), next)) :
    0 < amountIn ∧ 0 < minOut ∧ minOut ≤ outAmt ∧ outAmt = amountOut ∧ 0 ≤ swapFee ∧ swapFee ≤ amountIn ∧
    sumBalances tokenIn next.state.store addrs.fiveParties = sumBalances tokenIn env.state.store addrs.fiveParties ∧
    sumBalances tokenOut next.state.store addrs.fiveParties = sumBalances tokenOut env.state.store addrs.fiveParties ∧
    sacBalOf tokenIn next.state.store addrs.controllerId = sacBalOf tokenIn env.state.store addrs.controllerId - amountIn ∧
    sacBalOf tokenOut next.state.store addrs.controllerId = sacBalOf tokenOut env.state.store addrs.controllerId + outAmt ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenIn, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨tokenOut, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenIn⟩ → next.state.store slot = env.state.store slot) := by
  unfold swapLeg at hLeg
  obtain ⟨e1, hG, hExec⟩ := result_bind_ok hLeg; obtain ⟨_, hGStore, _⟩ := addInvokerTransferGrant_ok hG
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨h1, h2, h3, rfl, _, hSfGe, hSfLe, _, hSumIn, hSumOut, hDeltas, hSlot, _⟩ :=
    mockSwapAggregator_conservation_and_bounds addrs e1 next _ swapFee outAmt hDist hTokIn hTokOut hC5 hC5 hExec
  have hD := hDeltas hTokNe (dist_CSw hDist) (dist_CFr hDist) (dist_CSw hDist); dsimp only at hD
  exact ⟨h1, h2, h3, rfl, hSfGe, hSfLe, by simpa [hGStore] using hSumIn, by simpa [hGStore] using hSumOut,
    by simpa [hGStore] using hD.1, by simpa [hGStore] using hD.2.2,
    fun slot hNT hNI hNO hNF => by simpa [hGStore] using hSlot slot hNT hNI hNO hNF⟩

/-! ### 3.2–3.5 Shared Strategy Commit Combinators & Multiply / Repay-Collateral / Swap-Collateral / Swap-Debt -/

private def supplyToPoolCommitLeg (addrs : ProtocolAddrs) (env : EnvState)
    (hubId accountId : Nat) (colToken : Auth.ContractId) (colAmt : Int)
    (colMkt : PoolMarketState) (nextAccount : AccountPositionState)
    (ctrlTopic : String) (ctrlEvAmt : Int) : Result EnvState := do
  let e1 ← sacTransferOn env colToken (.contract addrs.controllerId) (.contract addrs.poolId) colAmt
  let nextMkt : PoolMarketState :=
    { colMkt with cash := colMkt.cash + colAmt, totalSupplied := colMkt.totalSupplied + colAmt }
  let e2 ← invokeWriteEmit e1 addrs.poolId "supply" [StellarAsset.intValue colAmt]
    poolMarketCodec ⟨hubId, colToken⟩ nextMkt "pool_supply" (StellarAsset.intValue colAmt)
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec accountId nextAccount
  emitEventOn e3 addrs.controllerId [.symbol ctrlTopic.toUTF8] (StellarAsset.intValue ctrlEvAmt)

private theorem supplyToPoolCommitLeg_unhealthy_fails {addrs : ProtocolAddrs} {env : EnvState}
    {hubId accountId : Nat} {colToken : Auth.ContractId} {colAmt : Int}
    {colMkt : PoolMarketState} {nextAccount : AccountPositionState}
    {ctrlTopic : String} {ctrlEvAmt : Int} (hUnh : nextAccount.isHealthyLtv = false) :
    supplyToPoolCommitLeg addrs env hubId accountId colToken colAmt colMkt nextAccount ctrlTopic ctrlEvAmt =
      fail .panic := by
  unfold supplyToPoolCommitLeg; step_sac; step_we; simp [hUnh]

private theorem supplyToPoolCommitLeg_spec {addrs : ProtocolAddrs} {env next : EnvState}
    {hubId accountId : Nat} {colToken : Auth.ContractId} {colAmt : Int}
    {colMkt : PoolMarketState} {nextAccount : AccountPositionState}
    {ctrlTopic : String} {ctrlEvAmt : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs colToken)
    (hLeg : supplyToPoolCommitLeg addrs env hubId accountId colToken colAmt colMkt nextAccount ctrlTopic ctrlEvAmt = ok next) :
    nextAccount.isHealthyLtv = true ∧
    (∀ tok, tok ≠ colToken → tok ≠ addrs.poolId → tok ≠ addrs.controllerId → ∀ p,
      sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    sacBalOf colToken next.state.store addrs.controllerId =
      sacBalOf colToken env.state.store addrs.controllerId - colAmt ∧
    sumBalances colToken next.state.store addrs.fiveParties =
      sumBalances colToken env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨colToken, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨hubId, colToken⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue ctrlEvAmt, false, true⟩] := by
  unfold supplyToPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨⟨⟩, hH, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e3, h3, h4⟩ := result_bind_ok hLeg
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, h2Slot, h2Tok, _⟩ := invokeWriteEmit_spec h2
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h3 h4
  refine ⟨requireCond_eq_ok hH, fun tok hNTk hNP hNC p => ?_, ?_, ?_, fun slot hNT hNCol hNP hNC => ?_, hTailEv⟩
  · rw [hTailBal tok hNC p, h2Tok tok hNP p, sacTransferOn_preserves_other_token hNTk h1 p]
  · rw [hTailBal colToken hTok.2.1 addrs.controllerId, h2Tok colToken hTok.1 addrs.controllerId, h1Eff.1]
  · rw [sumBalances_congr fun p _ => hTailBal colToken hTok.2.1 p,
      sumBalances_congr fun p _ => h2Tok colToken hTok.1 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h1]
  · rw [hTailSlot slot hNC, h2Slot slot hNP, sacTransferOn_preserves_non_sac_slots h1 slot hNT hNCol]

private def repayPoolCommitLeg (addrs : ProtocolAddrs) (caller : StellarAsset.Address) (env : EnvState)
    (hubId accountId : Nat) (debtToken : Auth.ContractId) (repayAmt netRepay excess : Int)
    (debtMkt : PoolMarketState) (nextAccount : AccountPositionState)
    (ctrlTopic : String) : Result EnvState := do
  let e1 ← sacTransferOn env debtToken (.contract addrs.controllerId) (.contract addrs.poolId) repayAmt
  let nextMkt : PoolMarketState :=
    { debtMkt with cash := debtMkt.cash + netRepay, totalBorrowed := debtMkt.totalBorrowed - netRepay }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "repay" [StellarAsset.intValue repayAmt]
    debtToken (.contract addrs.poolId) (.contract addrs.controllerId) excess
    poolMarketCodec ⟨hubId, debtToken⟩ nextMkt "pool_repay" (StellarAsset.intValue netRepay)
  let e3 ← sacTransferOn e2 debtToken (.contract addrs.controllerId) caller excess
  let () ← requireCond nextAccount.isHealthyLtv
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec accountId nextAccount
  emitEventOn e4 addrs.controllerId [.symbol ctrlTopic.toUTF8] (StellarAsset.intValue netRepay)

private theorem repayPoolCommitLeg_unhealthy_fails {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {env : EnvState} {hubId accountId : Nat} {debtToken : Auth.ContractId} {repayAmt netRepay excess : Int}
    {debtMkt : PoolMarketState} {nextAccount : AccountPositionState} {ctrlTopic : String}
    (hUnh : nextAccount.isHealthyLtv = false) :
    repayPoolCommitLeg addrs caller env hubId accountId debtToken repayAmt netRepay excess
        debtMkt nextAccount ctrlTopic = fail .panic := by
  unfold repayPoolCommitLeg; step_sac; step_twe; step_sac; simp [hUnh]

private theorem repayPoolCommitLeg_spec {addrs : ProtocolAddrs} {env next : EnvState}
    {hubId accountId : Nat} {debtToken : Auth.ContractId} {repayAmt netRepay excess : Int}
    {debtMkt : PoolMarketState} {nextAccount : AccountPositionState} {ctrlTopic : String}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs debtToken)
    (hLeg : repayPoolCommitLeg addrs (.contract addrs.userId) env hubId accountId debtToken repayAmt
        netRepay excess debtMkt nextAccount ctrlTopic = ok next) :
    nextAccount.isHealthyLtv = true ∧
    (∀ tok, tok ≠ debtToken → tok ≠ addrs.poolId → tok ≠ addrs.controllerId → ∀ p,
      sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    sacBalOf debtToken next.state.store addrs.controllerId =
      sacBalOf debtToken env.state.store addrs.controllerId - repayAmt ∧
    sumBalances debtToken next.state.store addrs.fiveParties =
      sumBalances debtToken env.state.store addrs.fiveParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨debtToken, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨hubId, debtToken⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue netRepay, false, true⟩] := by
  unfold repayPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e3, h3, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨⟨⟩, hH, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e4, h4, h5⟩ := result_bind_ok hLeg
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 (dist_UC hDist).symm
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h4 h5
  refine ⟨requireCond_eq_ok hH, fun tok hNTk hNP hNC p => ?_, ?_, ?_, fun slot hNT hNDebt hNP hNC => ?_, hTailEv⟩
  · rw [hTailBal tok hNC p, sacTransferOn_preserves_other_token hNTk h3 p,
      h2Other tok hNTk hNP p, sacTransferOn_preserves_other_token hNTk h1 p]
  · rw [hTailBal debtToken hTok.2.1 addrs.controllerId, h3Eff.1, (h2Diff (dist_PC hDist)).2.1, h1Eff.1]; omega
  · rw [sumBalances_congr fun p _ => hTailBal debtToken hTok.2.1 p,
      sacTransferOn_conserves_sum hNodup5 hC5 hU5 h3,
      h2Sum addrs.fiveParties hNodup5 hP5 hC5,
      sacTransferOn_conserves_sum hNodup5 hC5 hP5 h1]
  · rw [hTailSlot slot hNC, sacTransferOn_preserves_non_sac_slots h3 slot hNT hNDebt,
      h2Slot slot hNT hNDebt hNP, sacTransferOn_preserves_non_sac_slots h1 slot hNT hNDebt]

private theorem poolToCtrlThenSwap_spec {addrs : ProtocolAddrs} {e1 e2 e4 : EnvState}
    {poolFunc topic : String} {args : List RuntimeVal} {key : MarketKey} {nextMkt : PoolMarketState}
    {evData : RuntimeVal} {tokIn tokOut : Auth.ContractId} {amtIn minOut amountOut : Int}
    {feeBps : Nat} {prevFee sf out : Int}
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs tokIn)
    (hTokOut : TokenDisjointFromContracts addrs tokOut) (hTokNe : tokIn ≠ tokOut)
    (hTr : invokeTransferWriteEmit e1 addrs.poolId poolFunc args tokIn (.contract addrs.poolId)
      (.contract addrs.controllerId) amtIn poolMarketCodec key nextMkt topic evData = ok e2)
    (hSwap : swapLeg addrs e2 tokIn tokOut amtIn minOut amountOut feeBps prevFee = ok ((sf, out), e4)) :
    minOut ≤ out ∧ out = amountOut ∧ 0 ≤ sf ∧ sf ≤ amtIn ∧
    sumBalances tokIn e4.state.store addrs.fiveParties = sumBalances tokIn e1.state.store addrs.fiveParties ∧
    sumBalances tokOut e4.state.store addrs.fiveParties = sumBalances tokOut e1.state.store addrs.fiveParties ∧
    sacBalOf tokIn e4.state.store addrs.controllerId = sacBalOf tokIn e1.state.store addrs.controllerId ∧
    sacBalOf tokOut e4.state.store addrs.controllerId = sacBalOf tokOut e1.state.store addrs.controllerId + out ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ o, slot ≠ ⟨tokIn, .persistent, SacContractBalance.key o⟩) →
      (∀ o, slot ≠ ⟨tokOut, .persistent, SacContractBalance.key o⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey key⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokIn⟩ →
      e4.state.store slot = e1.state.store slot) := by
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTokIn.1 hTr
  obtain ⟨_, _, hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    swapLeg_spec hDist hTokIn hTokOut hTokNe hSwap
  refine ⟨hSlip, rfl, hSfGe, hSfLe, ?_, ?_, ?_, ?_, fun slot hNT hNI hNO hNP hNSw => ?_⟩
  · rw [h4SumIn, h2Sum addrs.fiveParties hNodup5 hP5 hC5]
  · rw [h4SumOut, sumBalances_congr fun p _ => h2Other tokOut hTokNe.symm hTokOut.1 p]
  · rw [h4CtrlIn, (h2Diff (dist_PC hDist)).2.1]; omega
  · rw [h4CtrlOut, h2Other tokOut hTokNe.symm hTokOut.1 addrs.controllerId]
  · rw [h4Slot slot hNT hNI hNO hNSw, h2Slot slot hNT hNI hNP]

structure MultiplyRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  initialCol : Int
  debtAmount : Int
  strategyFee : Int
  minColOut : Int
  swappedColOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

def multiplyFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest) : Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.debtTokenId ≠ req.colTokenId ∧ 0 ≤ req.initialCol ∧
    0 < req.debtAmount ∧ 0 ≤ req.strategyFee ∧ req.strategyFee < req.debtAmount))
  let borrowedNet := req.debtAmount - req.strategyFee
  let () ← requireCond (decide (borrowedNet ≤ req.debtMarket.cash))
  let e2 ← sacTransferOn e1 req.colTokenId caller (.contract addrs.controllerId) req.initialCol
  let nextDebtMarket : PoolMarketState := { req.debtMarket with
    cash := req.debtMarket.cash - borrowedNet,
    totalBorrowed := req.debtMarket.totalBorrowed + req.debtAmount,
    revenue := req.debtMarket.revenue + req.strategyFee }
  let e3 ← invokeTransferWriteEmit e2 addrs.poolId "create_strategy" [StellarAsset.intValue req.debtAmount]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) borrowedNet
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ nextDebtMarket "pool_strategy_borrow" (StellarAsset.intValue borrowedNet)
  let swapRes ← swapLeg addrs e3 req.debtTokenId req.colTokenId borrowedNet req.minColOut req.swappedColOut req.swapFeeBps req.prevSwapFeeAccrued
  let totalCol := req.initialCol + swapRes.1.2
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + totalCol, debt := req.account.debt + req.debtAmount }
  let e9 ← supplyToPoolCommitLeg addrs swapRes.2 req.hubId req.accountId req.colTokenId totalCol req.colMarket nextAccount "multiply" totalCol
  ok ((nextAccount, swapRes.1.1, totalCol), e9)

theorem multiplyFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : MultiplyRequest)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (multiplyFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem multiplyFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest) (hSlip : req.swappedColOut < req.minColOut) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold multiplyFlow
  step_auth; step_cond; step_cond; step_sac; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem multiplyFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral + (req.initialCol + req.swappedColOut), debt := req.account.debt + req.debtAmount } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold multiplyFlow
  step_auth; step_cond; step_cond; step_sac; step_twe
  rcases okOrPanic_swapLeg_exact addrs _ req.debtTokenId req.colTokenId _ req.minColOut
      req.swappedColOut req.swapFeeBps req.prevSwapFeeAccrued with ⟨e5, hSwap⟩ | hSwap
  · rw [hSwap, bind_ok]; dsimp only; rw [supplyToPoolCommitLeg_unhealthy_fails hUnhealthy]; simp
  · rw [hSwap]; simp

/-- Multiply strategy security theorem (5-party SAC conservation, zero stranded tokens, swap bounds, health, isolation, event). -/
theorem multiplyFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : MultiplyRequest) (aOut : AccountPositionState) (swapFee totalCol : Int)
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId) (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hFlow : multiplyFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, totalCol), next)) :
    aOut.isHealthyLtv = true ∧ 0 ≤ swapFee ∧ swapFee ≤ req.debtAmount - req.strategyFee ∧
    req.minColOut ≤ req.swappedColOut ∧ totalCol = req.initialCol + req.swappedColOut ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties = sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties = sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId = sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId = sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.debtTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "multiply".toUTF8], StellarAsset.intValue totalCol, false, true⟩] := by
  unfold multiplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, co⟩, e5⟩, h45, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hC5 : addrs.controllerId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hDebtTok hColTok hTokNe h3 h45
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv⟩ := supplyToPoolCommitLeg_spec hDist hColTok hLeg
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UC hDist)
  refine ⟨hH, hSfGe, hSfLe, hSlip, rfl, ?_, ?_, ?_, ?_, fun slot hNT hND hNC hNP1 hNP2 hNSw hNCtrl => ?_, hLegEv⟩
  · rw [sumBalances_congr fun p _ => hLegOther req.debtTokenId hTokNe hDebtTok.1 hDebtTok.2.1 p, h4SumIn,
      sacTransferOn_preserves_other_token_sum hTokNe h2, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  · rw [hLegSum, h4SumOut, sacTransferOn_conserves_sum hNodup5 hU5 hC5 h2, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  · rw [hLegOther req.debtTokenId hTokNe hDebtTok.1 hDebtTok.2.1 addrs.controllerId, h4CtrlIn,
      sacTransferOn_preserves_other_token hTokNe h2 addrs.controllerId, requireAuth_preserves_sacBal h1]
  · rw [hLegCtrl, h4CtrlOut, h2Eff.2.1, requireAuth_preserves_sacBal h1]; dsimp only; omega
  · rw [hLegSlot slot hNT hNC hNP2 hNCtrl, h4Slot slot hNT hND hNC hNP1 hNSw,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNC, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 3.3 Repay Debt with Collateral Strategy (`contracts/controller/src/strategies/repay_debt_with_collateral.rs`) -/

structure RepayWithCollateralRequest where
  accountId : Nat
  hubId : Nat
  colTokenId : Auth.ContractId
  debtTokenId : Auth.ContractId
  colAmount : Int
  minDebtOut : Int
  swappedDebtOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  colMarket : PoolMarketState
  debtMarket : PoolMarketState
  account : AccountPositionState

def repayWithCollateralFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : RepayWithCollateralRequest) :
    Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.colTokenId ≠ req.debtTokenId ∧ 0 < req.colAmount ∧
    req.colAmount ≤ req.account.collateral ∧ req.colAmount ≤ req.colMarket.cash ∧ 0 < req.account.debt))
  -- 1. Withdraw collateral from pool into controller custody
  let nextColMarket : PoolMarketState :=
    { req.colMarket with
      cash := req.colMarket.cash - req.colAmount
      totalSupplied := req.colMarket.totalSupplied - req.colAmount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw"
    [StellarAsset.intValue req.colAmount]
    req.colTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.colAmount
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ nextColMarket
    "pool_withdraw" (StellarAsset.intValue req.colAmount)
  let swapRes ← swapLeg addrs e2 req.colTokenId req.debtTokenId
    req.colAmount req.minDebtOut req.swappedDebtOut req.swapFeeBps req.prevSwapFeeAccrued
  let swapFee := swapRes.1.1
  let debtOut := swapRes.1.2
  let e4 := swapRes.2
  let netRepay := min debtOut req.account.debt
  let excess := debtOut - netRepay
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral - req.colAmount, debt := req.account.debt - netRepay }
  let e9 ← repayPoolCommitLeg addrs caller e4 req.hubId req.accountId req.debtTokenId
    debtOut netRepay excess req.debtMarket nextAccount "repay_with_collateral"
  ok ((nextAccount, swapFee, excess), e9)

theorem repayWithCollateralFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : RepayWithCollateralRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs (.account caller)) env req =
      (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem repayWithCollateralFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralRequest)
    (hSlip : req.swappedDebtOut < req.minDebtOut) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold repayWithCollateralFlow
  step_auth; step_cond; step_twe
  rw [swapLeg_slippage_fails hSlip]; simp

theorem repayWithCollateralFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralRequest)
    (hUnhealthy : ({ req.account with
        collateral := req.account.collateral - req.colAmount,
        debt := req.account.debt - min req.swappedDebtOut req.account.debt } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold repayWithCollateralFlow
  step_auth; step_cond; step_twe
  rcases okOrPanic_swapLeg_exact addrs _ req.colTokenId req.debtTokenId _ req.minDebtOut
      req.swappedDebtOut req.swapFeeBps req.prevSwapFeeAccrued with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap, bind_ok]; dsimp only
    rw [repayPoolCommitLeg_unhealthy_fails hUnhealthy]; simp
  · rw [hSwap]; simp

theorem repayWithCollateralFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : RepayWithCollateralRequest) (aOut : AccountPositionState) (swapFee excess : Int)
    (hDist : addrs.Distinct) (hColTok : TokenDisjointFromContracts addrs req.colTokenId) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hFlow : repayWithCollateralFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, excess), next)) :
    aOut.isHealthyLtv = true ∧ 0 ≤ swapFee ∧ swapFee ≤ req.colAmount ∧ req.minDebtOut ≤ req.swappedDebtOut ∧
    0 ≤ excess ∧ min req.swappedDebtOut req.account.debt + excess = req.swappedDebtOut ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties = sumBalances req.colTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.debtTokenId next.state.store addrs.fiveParties = sumBalances req.debtTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId = sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId = sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.colTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "repay_with_collateral".toUTF8],
        StellarAsset.intValue (min req.swappedDebtOut req.account.debt), false, true⟩] := by
  unfold repayWithCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, dOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hColTok hDebtTok hTokNe h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv⟩ := repayPoolCommitLeg_spec hDist hDebtTok hLeg
  refine ⟨hH, hSfGe, hSfLe, hSlip, by omega, by omega, ?_, ?_, ?_, ?_, fun slot hNT hNC hND hNP1 hNP2 hNSw hNCtrl => ?_, hLegEv⟩
  · rw [sumBalances_congr fun p _ => hLegOther req.colTokenId hTokNe hColTok.1 hColTok.2.1 p, h4SumIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  · rw [hLegSum, h4SumOut, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  · rw [hLegOther req.colTokenId hTokNe hColTok.1 hColTok.2.1 addrs.controllerId, h4CtrlIn, requireAuth_preserves_sacBal h1]
  · rw [hLegCtrl, h4CtrlOut, requireAuth_preserves_sacBal h1]; dsimp only; omega
  · rw [hLegSlot slot hNT hND hNP2 hNCtrl, h4Slot slot hNT hNC hND hNP1 hNSw, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 3.4 Swap Collateral Strategy (`contracts/controller/src/strategies/swap_collateral.rs`) -/

structure SwapCollateralRequest where
  accountId : Nat
  hubId : Nat
  oldColTokenId : Auth.ContractId
  newColTokenId : Auth.ContractId
  fromAmount : Int
  minNewColOut : Int
  swappedNewColOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  oldColMarket : PoolMarketState
  newColMarket : PoolMarketState
  account : AccountPositionState

def swapCollateralFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest) : Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.oldColTokenId ≠ req.newColTokenId ∧ 0 < req.fromAmount ∧
    req.fromAmount ≤ req.account.collateral ∧ req.fromAmount ≤ req.oldColMarket.cash))
  let nextOldMarket : PoolMarketState :=
    { req.oldColMarket with cash := req.oldColMarket.cash - req.fromAmount, totalSupplied := req.oldColMarket.totalSupplied - req.fromAmount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw" [StellarAsset.intValue req.fromAmount]
    req.oldColTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.fromAmount
    poolMarketCodec ⟨req.hubId, req.oldColTokenId⟩ nextOldMarket "pool_withdraw" (StellarAsset.intValue req.fromAmount)
  let swapRes ← swapLeg addrs e2 req.oldColTokenId req.newColTokenId req.fromAmount req.minNewColOut req.swappedNewColOut req.swapFeeBps req.prevSwapFeeAccrued
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral - req.fromAmount, collateralAlt := req.account.collateralAlt + swapRes.1.2 }
  let e8 ← supplyToPoolCommitLeg addrs swapRes.2 req.hubId req.accountId req.newColTokenId swapRes.1.2 req.newColMarket nextAccount "swap_collateral" swapRes.1.2
  ok ((nextAccount, swapRes.1.1, swapRes.1.2), e8)

theorem swapCollateralFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SwapCollateralRequest)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (swapCollateralFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem swapCollateralFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest) (hSlip : req.swappedNewColOut < req.minNewColOut) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapCollateralFlow
  step_auth; step_cond; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem swapCollateralFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral - req.fromAmount, collateralAlt := req.account.collateralAlt + req.swappedNewColOut } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapCollateralFlow
  step_auth; step_cond; step_twe
  rcases okOrPanic_swapLeg_exact addrs _ req.oldColTokenId req.newColTokenId _ req.minNewColOut
      req.swappedNewColOut req.swapFeeBps req.prevSwapFeeAccrued with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap, bind_ok]; dsimp only; rw [supplyToPoolCommitLeg_unhealthy_fails hUnhealthy]; simp
  · rw [hSwap]; simp

theorem swapCollateralFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : SwapCollateralRequest)
    (aOut : AccountPositionState) (swapFee newColOut : Int)
    (hDist : addrs.Distinct) (hOldTok : TokenDisjointFromContracts addrs req.oldColTokenId) (hNewTok : TokenDisjointFromContracts addrs req.newColTokenId)
    (hFlow : swapCollateralFlow addrs caller env req = ok ((aOut, swapFee, newColOut), next)) :
    aOut.isHealthyLtv = true ∧ 0 ≤ swapFee ∧ swapFee ≤ req.fromAmount ∧ req.minNewColOut ≤ newColOut ∧ newColOut = req.swappedNewColOut ∧
    sumBalances req.oldColTokenId next.state.store addrs.fiveParties = sumBalances req.oldColTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.newColTokenId next.state.store addrs.fiveParties = sumBalances req.newColTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.oldColTokenId next.state.store addrs.controllerId = sacBalOf req.oldColTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.newColTokenId next.state.store addrs.controllerId = sacBalOf req.newColTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.oldColTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.newColTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.oldColTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.newColTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.oldColTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "swap_collateral".toUTF8], StellarAsset.intValue newColOut, false, true⟩] := by
  unfold swapCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, nOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hOldTok hNewTok hTokNe h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv⟩ := supplyToPoolCommitLeg_spec hDist hNewTok hLeg
  refine ⟨hH, hSfGe, hSfLe, hSlip, rfl, ?_, ?_, ?_, ?_, fun slot hNT hNOld hNNew hNP1 hNP2 hNSw hNCtrl => ?_, hLegEv⟩
  · rw [sumBalances_congr fun p _ => hLegOther req.oldColTokenId hTokNe hOldTok.1 hOldTok.2.1 p, h4SumIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.oldColTokenId p]
  · rw [hLegSum, h4SumOut, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.newColTokenId p]
  · rw [hLegOther req.oldColTokenId hTokNe hOldTok.1 hOldTok.2.1 addrs.controllerId, h4CtrlIn, requireAuth_preserves_sacBal h1]
  · rw [hLegCtrl, h4CtrlOut, requireAuth_preserves_sacBal h1]; dsimp only; omega
  · rw [hLegSlot slot hNT hNNew hNP2 hNCtrl, h4Slot slot hNT hNOld hNNew hNP1 hNSw, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 3.5 Swap Debt Strategy (`contracts/controller/src/strategies/swap_debt.rs`) -/

structure SwapDebtRequest where
  accountId : Nat
  hubId : Nat
  oldDebtTokenId : Auth.ContractId
  newDebtTokenId : Auth.ContractId
  newDebtAmount : Int
  strategyFee : Int
  minOldDebtOut : Int
  swappedOldDebtOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  oldDebtMarket : PoolMarketState
  newDebtMarket : PoolMarketState
  account : AccountPositionState

def swapDebtFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest) : Result ((AccountPositionState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (req.oldDebtTokenId ≠ req.newDebtTokenId ∧ 0 < req.newDebtAmount ∧
    0 ≤ req.strategyFee ∧ req.strategyFee < req.newDebtAmount ∧ 0 < req.account.debt))
  let borrowedNet := req.newDebtAmount - req.strategyFee
  let () ← requireCond (decide (borrowedNet ≤ req.newDebtMarket.cash))
  let nextNewDebtMarket : PoolMarketState := { req.newDebtMarket with
    cash := req.newDebtMarket.cash - borrowedNet,
    totalBorrowed := req.newDebtMarket.totalBorrowed + req.newDebtAmount,
    revenue := req.newDebtMarket.revenue + req.strategyFee }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "create_strategy" [StellarAsset.intValue req.newDebtAmount]
    req.newDebtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) borrowedNet
    poolMarketCodec ⟨req.hubId, req.newDebtTokenId⟩ nextNewDebtMarket "pool_strategy_borrow" (StellarAsset.intValue borrowedNet)
  let swapRes ← swapLeg addrs e2 req.newDebtTokenId req.oldDebtTokenId borrowedNet req.minOldDebtOut req.swappedOldDebtOut req.swapFeeBps req.prevSwapFeeAccrued
  let netRepay := min swapRes.1.2 req.account.debt
  let excess := swapRes.1.2 - netRepay
  let nextAccount : AccountPositionState :=
    { req.account with debt := req.account.debt - netRepay, debtAlt := req.account.debtAlt + req.newDebtAmount }
  let e9 ← repayPoolCommitLeg addrs caller swapRes.2 req.hubId req.accountId req.oldDebtTokenId swapRes.1.2 netRepay excess req.oldDebtMarket nextAccount "swap_debt"
  ok ((nextAccount, swapRes.1.1, excess), e9)

theorem swapDebtFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : SwapDebtRequest)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (swapDebtFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem swapDebtFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest) (hSlip : req.swappedOldDebtOut < req.minOldDebtOut) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapDebtFlow
  step_auth; step_cond; step_cond; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem swapDebtFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest)
    (hUnhealthy : ({ req.account with debt := req.account.debt - min req.swappedOldDebtOut req.account.debt, debtAlt := req.account.debtAlt + req.newDebtAmount } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapDebtFlow
  step_auth; step_cond; step_cond; step_twe
  rcases okOrPanic_swapLeg_exact addrs _ req.newDebtTokenId req.oldDebtTokenId _ req.minOldDebtOut
      req.swappedOldDebtOut req.swapFeeBps req.prevSwapFeeAccrued with ⟨e4, hSwap⟩ | hSwap
  · rw [hSwap, bind_ok]; dsimp only; rw [repayPoolCommitLeg_unhealthy_fails hUnhealthy]; simp
  · rw [hSwap]; simp

theorem swapDebtFlow_conservation_no_stranded_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SwapDebtRequest) (aOut : AccountPositionState) (swapFee excess : Int)
    (hDist : addrs.Distinct) (hOldTok : TokenDisjointFromContracts addrs req.oldDebtTokenId) (hNewTok : TokenDisjointFromContracts addrs req.newDebtTokenId)
    (hFlow : swapDebtFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, excess), next)) :
    aOut.isHealthyLtv = true ∧ 0 ≤ swapFee ∧ swapFee ≤ req.newDebtAmount - req.strategyFee ∧
    req.minOldDebtOut ≤ req.swappedOldDebtOut ∧ 0 ≤ excess ∧ min req.swappedOldDebtOut req.account.debt + excess = req.swappedOldDebtOut ∧
    sumBalances req.newDebtTokenId next.state.store addrs.fiveParties = sumBalances req.newDebtTokenId env.state.store addrs.fiveParties ∧
    sumBalances req.oldDebtTokenId next.state.store addrs.fiveParties = sumBalances req.oldDebtTokenId env.state.store addrs.fiveParties ∧
    sacBalOf req.newDebtTokenId next.state.store addrs.controllerId = sacBalOf req.newDebtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.oldDebtTokenId next.state.store addrs.controllerId = sacBalOf req.oldDebtTokenId env.state.store addrs.controllerId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.newDebtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.oldDebtTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.newDebtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.oldDebtTokenId⟩⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.newDebtTokenId⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "swap_debt".toUTF8],
        StellarAsset.intValue (min req.swappedOldDebtOut req.account.debt), false, true⟩] := by
  unfold swapDebtFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, rOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hNewTok hOldTok hTokNe.symm h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv⟩ := repayPoolCommitLeg_spec hDist hOldTok hLeg
  refine ⟨hH, hSfGe, hSfLe, hSlip, by omega, by omega, ?_, ?_, ?_, ?_, fun slot hNT hNNew hNOld hNP1 hNP2 hNSw hNCtrl => ?_, hLegEv⟩
  · rw [sumBalances_congr fun p _ => hLegOther req.newDebtTokenId hTokNe.symm hNewTok.1 hNewTok.2.1 p, h4SumIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.newDebtTokenId p]
  · rw [hLegSum, h4SumOut, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.oldDebtTokenId p]
  · rw [hLegOther req.newDebtTokenId hTokNe.symm hNewTok.1 hNewTok.2.1 addrs.controllerId, h4CtrlIn, requireAuth_preserves_sacBal h1]
  · rw [hLegCtrl, h4CtrlOut, requireAuth_preserves_sacBal h1]; dsimp only; omega
  · rw [hLegSlot slot hNT hNOld hNP2 hNCtrl, h4Slot slot hNT hNNew hNOld hNP1 hNSw, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 3.6a Pull-Based Pool Flash Loan Flow (`contracts/pool/src/ops/flash.rs` + `controller/src/strategies/flash_loan.rs`) -/

/-- Half-up flash loan fee before the 1-stroop minimum floor. -/
def flashFeeHalfUp (amount : Int) (feeBps : Nat) : Int :=
  (amount * (feeBps : Int) + BPS / 2) / BPS

theorem flashFeeHalfUp_isHalfUp (amount : Int) (feeBps : Nat) :
    FixedPoint.HalfUpSpec.IsHalfUp (amount * (feeBps : Int)) BPS (flashFeeHalfUp amount feeBps) := by
  unfold FixedPoint.HalfUpSpec.IsHalfUp flashFeeHalfUp BPS; omega

/-- Flash loan fee matching `Bps::flash_loan_fee_on` (`common/src/math/fp.rs:492-499`,
`contracts/pool/src/ops/flash.rs:108`): rounds half up, with a 1-stroop minimum floor
whenever `feeBps > 0` and half-up rounding produces `0`. -/
def flashFee (amount : Int) (feeBps : Nat) : Int :=
  let h := flashFeeHalfUp amount feeBps
  if 0 < feeBps ∧ h = 0 then 1 else h

theorem flashFee_nonneg {amount : Int} (hAmt : 0 ≤ amount) (feeBps : Nat) :
    0 ≤ flashFee amount feeBps := by
  unfold flashFee flashFeeHalfUp BPS; dsimp only
  have : 0 ≤ (amount * (feeBps : Int) + 10000 / 2) / 10000 :=
    Int.ediv_nonneg (by have := Int.mul_nonneg hAmt (by omega : (0 : Int) ≤ feeBps); omega) (by decide)
  split <;> omega

theorem flashFee_pos_of_pos_bps {amount : Int} (hAmt : 0 ≤ amount) {feeBps : Nat}
    (hBps : 0 < feeBps) : 1 ≤ flashFee amount feeBps := by
  unfold flashFee flashFeeHalfUp BPS; dsimp only
  have : 0 ≤ (amount * (feeBps : Int) + 10000 / 2) / 10000 :=
    Int.ediv_nonneg (by have := Int.mul_nonneg hAmt (by omega : (0 : Int) ≤ feeBps); omega) (by decide)
  split <;> omega

theorem flashFee_zero_of_zero_bps (amount : Int) : flashFee amount 0 = 0 := by
  unfold flashFee flashFeeHalfUp BPS; simp

theorem flashFee_eq_halfUp_or_floor (amount : Int) (feeBps : Nat) :
    (flashFee amount feeBps = flashFeeHalfUp amount feeBps ∧
      FixedPoint.HalfUpSpec.IsHalfUp (amount * (feeBps : Int)) BPS (flashFee amount feeBps)) ∨
    (0 < feeBps ∧ flashFeeHalfUp amount feeBps = 0 ∧ flashFee amount feeBps = 1) := by
  unfold flashFee; dsimp only; split
  · rename_i h; right; exact ⟨h.1, h.2, rfl⟩
  · left; exact ⟨rfl, flashFeeHalfUp_isHalfUp amount feeBps⟩

/-- Error code for `FlashLoanError::InvalidFlashloanRepay`. -/
def FLASH_REPAY_ERR : UInt32 := 2001

/-- Receiver behavior inside `execute_flash_loan`: `approveRepayment` (pull-based) or
`directPush` (rejected by post-callback balance check). -/
inductive FlashCallbackAction where
  | approveRepayment (approvedAmount : Int) (liveUntil : UInt32)
  | directPush (pushedAmount : Int)
  deriving DecidableEq, Repr

structure PoolFlashLoanRequest where
  hubId : Nat
  tokenId : Auth.ContractId
  receiverId : Auth.ContractId
  amount : Int
  callback : FlashCallbackAction
  market : PoolMarketState

private def getHostState : ExceptT HostError (StateM LedgerState.State) LedgerState.State :=
  fun st => (.ok st, st)

private def requireHostCond (c : Bool) (code : UInt32) :
    ExceptT HostError (StateM LedgerState.State) Unit :=
  if c then pure () else throw (.contractError code)

private theorem exceptState_get_ok {st midSt s : LedgerState.State}
    (h : getHostState.run st = (.ok s, midSt)) : s = st ∧ midSt = st := by
  obtain ⟨h1, rfl⟩ := Prod.mk.inj h; exact ⟨(Except.ok.inj h1).symm, rfl⟩

private theorem exceptState_requireHostCond_ok {c : Bool} {code : UInt32}
    {st midSt : LedgerState.State} (h : (requireHostCond c code).run st = (.ok (), midSt)) :
    c = true ∧ midSt = st := by
  unfold requireHostCond at h; cases hc : c
  · simp only [hc, Bool.false_eq_true, ↓reduceIte, ExceptT.run, throw, throwThe,
      MonadExceptOf.throw, ExceptT.mk, Pure.pure, StateT.pure] at h
    cases (Prod.mk.inj h).1
  · simp only [hc, ↓reduceIte, ExceptT.run, Pure.pure, ExceptT.pure] at h
    exact ⟨rfl, (Prod.mk.inj h).2.symm⟩

private def flashCallbackBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : PoolFlashLoanRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
  match req.callback with
  | .approveRepayment approvedAmt liveUntil => do
    nestedSacApprove baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId) approvedAmt liveUntil
    pure .void
  | .directPush pushedAmt => do
    nestedSacTransfer baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId) pushedAmt
    pure .void

/-- Inner Pool body of `poolFlashLoanFlow` (`contracts/pool/src/ops/flash.rs:53-70, 169-192`). -/
def poolFlashLoanBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : PoolFlashLoanRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
  fun st0 =>
    let preBal := sacBalOf req.tokenId st0.store addrs.poolId
    let fee := flashFee req.amount req.market.flashloanFeeBps
    let totalRepayment := req.amount + fee
    let afterPayout := preBal - req.amount
    let afterRepayment := preBal + fee
    (do
      nestedSacTransfer baseCtx req.tokenId (.contract addrs.poolId) (.contract req.receiverId) req.amount
      let stAfterPayout ← getHostState
      requireHostCond (decide (sacBalOf req.tokenId stAfterPayout.store addrs.poolId = afterPayout)) FLASH_REPAY_ERR
      let _ ← (LedgerState.call .prohibited req.receiverId "execute_flash_loan"
        [StellarAsset.intValue req.amount, StellarAsset.intValue fee]
        (flashCallbackBody addrs baseCtx req) : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
      let stAfterCb ← getHostState
      requireHostCond (decide (sacBalOf req.tokenId stAfterCb.store addrs.poolId = afterPayout)) FLASH_REPAY_ERR
      let allowed ← nestedSacAllowance baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)
      requireHostCond (decide (totalRepayment ≤ allowed)) FLASH_REPAY_ERR
      nestedSacTransferFrom baseCtx req.tokenId (.contract addrs.poolId)
        (.contract req.receiverId) (.contract addrs.poolId) totalRepayment
      let stAfterPull ← getHostState
      requireHostCond (decide (sacBalOf req.tokenId stAfterPull.store addrs.poolId = afterRepayment)) FLASH_REPAY_ERR
      nestedStorageSet baseCtx addrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩
        { req.market with cash := req.market.cash + fee, revenue := req.market.revenue + fee }
      nestedEmitEvent addrs.poolId [.symbol "flash_loan".toUTF8] (StellarAsset.intValue fee)
      pure (StellarAsset.intValue fee)).run st0

private theorem poolFlashLoanBody_ok_elim {addrs : ProtocolAddrs} {baseCtx : LedgerState.Context}
    {req : PoolFlashLoanRequest} {st0 childSt : LedgerState.State} {ret : RuntimeVal}
    (hRun : (poolFlashLoanBody addrs baseCtx req).run st0 = (.ok ret, childSt)) :
    let fee := flashFee req.amount req.market.flashloanFeeBps
    let preBal := sacBalOf req.tokenId st0.store addrs.poolId
    ∃ stPay stCb allowed stAfterAllow stAfterPull s2,
      (nestedSacTransfer baseCtx req.tokenId (.contract addrs.poolId) (.contract req.receiverId) req.amount).run st0 =
        (.ok (), stPay) ∧
      sacBalOf req.tokenId stPay.store addrs.poolId = preBal - req.amount ∧
      (∃ vCb, LedgerState.call .prohibited req.receiverId "execute_flash_loan"
        [StellarAsset.intValue req.amount, StellarAsset.intValue fee]
        (flashCallbackBody addrs baseCtx req) stPay = (.ok vCb, stCb)) ∧
      sacBalOf req.tokenId stCb.store addrs.poolId = preBal - req.amount ∧
      (nestedSacAllowance baseCtx req.tokenId (.contract req.receiverId) (.contract addrs.poolId)).run stCb =
        (.ok allowed, stAfterAllow) ∧
      req.amount + fee ≤ allowed ∧
      (nestedSacTransferFrom baseCtx req.tokenId (.contract addrs.poolId)
        (.contract req.receiverId) (.contract addrs.poolId) (req.amount + fee)).run stAfterAllow =
        (.ok (), stAfterPull) ∧
      sacBalOf req.tokenId stAfterPull.store addrs.poolId = preBal + fee ∧
      (nestedStorageSet baseCtx addrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩
        { req.market with cash := req.market.cash + fee, revenue := req.market.revenue + fee }).run stAfterPull =
        (.ok (), s2) ∧
      childSt = { s2 with events := (Events.publish s2.events addrs.poolId
        [.symbol "flash_loan".toUTF8] (StellarAsset.intValue fee)) } := by
  unfold poolFlashLoanBody at hRun; dsimp only [ExceptT.run] at hRun
  obtain ⟨⟨⟩, stPay, hPay, hR1⟩ := exceptState_bind_ok hRun
  obtain ⟨_, _, hGP, hR2⟩ := exceptState_bind_ok hR1
  obtain ⟨hGP1, hGP2⟩ := exceptState_get_ok hGP; rw [hGP1, hGP2] at hR2
  obtain ⟨⟨⟩, _, hChk1, hR3⟩ := exceptState_bind_ok hR2
  obtain ⟨hPayBalC, hChk1Eq⟩ := exceptState_requireHostCond_ok hChk1; rw [hChk1Eq] at hR3
  obtain ⟨vCb, stCb, hCall, hR4⟩ := exceptState_bind_ok hR3
  obtain ⟨_, _, hGC, hR5⟩ := exceptState_bind_ok hR4
  obtain ⟨hGC1, hGC2⟩ := exceptState_get_ok hGC; rw [hGC1, hGC2] at hR5
  obtain ⟨⟨⟩, _, hChk2, hR6⟩ := exceptState_bind_ok hR5
  obtain ⟨hCbBalC, hChk2Eq⟩ := exceptState_requireHostCond_ok hChk2; rw [hChk2Eq] at hR6
  obtain ⟨allowed, stAfterAllow, hAllow, hR7⟩ := exceptState_bind_ok hR6
  obtain ⟨⟨⟩, _, hChk3, hR8⟩ := exceptState_bind_ok hR7
  obtain ⟨hAllowC, hChk3Eq⟩ := exceptState_requireHostCond_ok hChk3; rw [hChk3Eq] at hR8
  obtain ⟨⟨⟩, stAfterPull, hPull, hR9⟩ := exceptState_bind_ok hR8
  obtain ⟨_, _, hGPu, hR10⟩ := exceptState_bind_ok hR9
  obtain ⟨hGPu1, hGPu2⟩ := exceptState_get_ok hGPu; rw [hGPu1, hGPu2] at hR10
  obtain ⟨⟨⟩, _, hChk4, hR11⟩ := exceptState_bind_ok hR10
  obtain ⟨hPullBalC, hChk4Eq⟩ := exceptState_requireHostCond_ok hChk4; rw [hChk4Eq] at hR11
  obtain ⟨⟨⟩, s2, hSet, hR12⟩ := exceptState_bind_ok hR11
  obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hR12
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS3 : { s2 with events := (Events.publish s2.events addrs.poolId [.symbol "flash_loan".toUTF8]
      (StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps))) } = s3 := (Prod.mk.inj hEv).2
  have hCh : s3 = childSt := (Prod.mk.inj hPure).2; subst hCh; subst hS3
  exact ⟨stPay, stCb, allowed, stAfterAllow, stAfterPull, s2, hPay, of_decide_eq_true hPayBalC,
    ⟨vCb, hCall⟩, of_decide_eq_true hCbBalC, hAllow, of_decide_eq_true hAllowC,
    hPull, of_decide_eq_true hPullBalC, hSet, rfl⟩

private theorem flashCallback_unfold {addrs : ProtocolAddrs} {baseCtx : LedgerState.Context}
    {req : PoolFlashLoanRequest} {stPay stCb : LedgerState.State} {vCb : RuntimeVal}
    (hCall : LedgerState.call .prohibited req.receiverId "execute_flash_loan"
      [StellarAsset.intValue req.amount, StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]
      (flashCallbackBody addrs baseCtx req) stPay = (.ok vCb, stCb)) :
    ∃ stInner,
      (flashCallbackBody addrs baseCtx req).run
        (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan",
          [StellarAsset.intValue req.amount,
           StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]⟩ stPay) =
        (.ok vCb, stInner) ∧ stCb = LedgerState.popAuthFrame stInner := by
  unfold LedgerState.call at hCall
  cases hRe : LedgerState.checkReentry .prohibited stPay.activeFrames req.receiverId with
  | error => simp [hRe] at hCall
  | ok u =>
    cases u; simp only [hRe] at hCall
    cases hRun : (ExceptT.run (flashCallbackBody addrs baseCtx req)
        (LedgerState.pushAuthFrame ⟨req.receiverId, "execute_flash_loan",
          [StellarAsset.intValue req.amount,
           StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]⟩ stPay)) with
    | mk res stInner =>
      rw [hRun] at hCall; cases res with
      | error => cases (Prod.mk.inj hCall).1
      | ok v =>
        obtain ⟨hV, rfl⟩ := Prod.mk.inj hCall
        have hV' : v = vCb := Except.ok.inj hV; subst hV'; exact ⟨stInner, rfl, rfl⟩

def poolFlashLoanFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : PoolFlashLoanRequest) :
    Result ((PoolMarketState × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (req.market.isFlashloanable &&
    decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId))
  let fee := flashFee req.amount req.market.flashloanFeeBps
  let res ← HostBridge.invokeContract e1 addrs.poolId "flash_loan"
    [StellarAsset.intValue req.amount] (poolFlashLoanBody addrs e1.ctx req)
  ok (({ req.market with cash := req.market.cash + fee, revenue := req.market.revenue + fee }, fee), res.2)

theorem poolFlashLoanFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : PoolFlashLoanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem poolFlashLoanFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (hDisabled : req.market.isFlashloanable = false) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold poolFlashLoanFlow; step_auth; simp [hDisabled]

private theorem poolFlashLoan_fail_of_body_impossible (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (hImp : ∀ (e1 : EnvState) childSt val,
      (req.market.isFlashloanable &&
        decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
          req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = true →
      (poolFlashLoanBody addrs e1.ctx req).run
        (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) =
        (.ok val, childSt) → False) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold poolFlashLoanFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.market.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId)) = true
  · rw [hCond, requireCond_true, bind_ok]
    have hInvFail : HostBridge.invokeContract e1 addrs.poolId "flash_loan"
        [StellarAsset.intValue req.amount] (poolFlashLoanBody addrs e1.ctx req) = .fail .panic := by
      unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call; dsimp only
      cases hRe : LedgerState.checkReentry .prohibited e1.state.activeFrames addrs.poolId with
      | error => simp [Except.map]
      | ok u =>
        cases u; dsimp only
        cases hRun : (poolFlashLoanBody addrs e1.ctx req).run
            (LedgerState.pushAuthFrame ⟨addrs.poolId, "flash_loan", [StellarAsset.intValue req.amount]⟩ e1.state) with
        | mk res childSt => cases res with
          | error => simp [Except.map]
          | ok val => exact absurd hRun (hImp e1 childSt val hCond)
    simp [hInvFail]
  · rw [Bool.eq_false_iff.mpr hCond]; simp

/-- Direct-push rejection (`contracts/pool/src/ops/flash.rs:66`). -/
theorem poolFlashLoanFlow_direct_push_rejected_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (pushedAmt : Int) (hCb : req.callback = .directPush pushedAmt) (hPosPush : 0 < pushedAmt) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  refine poolFlashLoan_fail_of_body_impossible addrs caller env req fun _ _ _ hCond hRun => ?_
  rw [Bool.and_eq_true] at hCond
  have hRecvNePool := (of_decide_eq_true hCond.2).2.2.1
  obtain ⟨stPay, stCb, _, _, _, _, _, hPayBal, ⟨vCb, hCall⟩, hCbBal, _⟩ := poolFlashLoanBody_ok_elim hRun
  obtain ⟨stInner, hCbRun, rfl⟩ := flashCallback_unfold hCall
  unfold flashCallbackBody at hCbRun; rw [hCb] at hCbRun
  obtain ⟨⟨⟩, stPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
  have hIn : stPush = stInner := (Prod.mk.inj hCbPure).2; subst hIn
  have hPushEff := (nestedSacTransfer_balance_effect hPush).2.2 hRecvNePool
  change sacBalOf req.tokenId stPush.store addrs.poolId = _ at hCbBal
  rw [hPushEff.2.1] at hCbBal
  change sacBalOf req.tokenId stPay.store addrs.poolId + pushedAmt = _ at hCbBal; omega

private theorem sacAllowance_read_after_write {ctx : LedgerState.StorageContext}
    {time : SorobanLean.Host.Storage.LedgerTime} {store written : LedgerState.Store}
    {owner spender : RuntimeVal} {amt allowed : Int} {liveUntil : UInt32}
    (hW : SacAllowance.write ctx time store owner spender amt liveUntil = .ok written)
    (hR : SacAllowance.read ctx time written owner spender = .ok allowed) :
    (allowed = 0 ∨ allowed = amt) ∧ SacContractBalance.Fits allowed := by
  have hValid : ¬(time.maxLiveUntil < liveUntil ∨ (0 < amt ∧ liveUntil < time.sequence)) := by
    intro hInv; rw [SacAllowance.write_bad_deadline _ _ _ _ _ _ _ hInv] at hW; contradiction
  obtain ⟨existing, hR0⟩ : ∃ existing, SacAllowance.readEntry ctx store owner spender = .ok existing := by
    unfold SacAllowance.write at hW; simp only [hValid, ↓reduceIte, Bind.bind, Except.bind] at hW
    obtain ⟨existing, hR0, _⟩ := SacContractBalance.successfulBind hW; exact ⟨existing, hR0⟩
  by_cases hSkip : existing = none ∧ amt ≤ 0
  · have hEqStore : written = store := by
      unfold SacAllowance.write at hW
      simp only [hValid, hR0, hSkip.1, hSkip.2, and_self, ↓reduceIte, Bind.bind, Except.bind,
        Pure.pure, Except.pure, Except.ok.injEq] at hW; exact hW.symm
    subst hEqStore
    have hZero := SacAllowance.read_missing ctx time written owner spender (hSkip.1 ▸ hR0)
    rw [hZero] at hR; simp only [Except.ok.injEq] at hR; subst allowed; exact ⟨Or.inl rfl, by decide⟩
  · obtain ⟨hFits, hVal, _, _⟩ := SacAllowance.write_effect ctx time store written owner spender amt liveUntil existing hR0 hSkip hW
    obtain ⟨opt, hEntry, hAvail⟩ := SacContractBalance.map_eq_ok hR
    have hOpt : opt = some ⟨amt, liveUntil⟩ := by
      unfold SacAllowance.readEntry SacContractBalance.readLedgerSlot at hEntry
      obtain ⟨rawOpt, hRaw, hDec⟩ := SacContractBalance.successfulBind hEntry
      obtain ⟨_, _, hPure⟩ := SacContractBalance.successfulBind hRaw
      simp only [Pure.pure, Except.pure, Except.ok.injEq] at hPure
      rw [hVal] at hPure; cases hPure
      simp only [Option.mapM, Functor.map, Except.map, SacAllowance.decode_encode ⟨amt, liveUntil⟩ hFits,
        Except.ok.injEq] at hDec; exact hDec.symm
    subst hOpt; unfold SacAllowance.available at hAvail
    by_cases hExp : liveUntil < time.sequence
    · simp only [hExp, ↓reduceIte] at hAvail; subst allowed; exact ⟨Or.inl rfl, by decide⟩
    · simp only [hExp, ↓reduceIte] at hAvail; subst allowed; exact ⟨Or.inr rfl, hFits⟩

/-- Insufficient-allowance rejection (`contracts/pool/src/ops/flash.rs:176-180`). -/
theorem poolFlashLoanFlow_insufficient_allowance_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (approvedAmt : Int) (liveUntil : UInt32)
    (hCb : req.callback = .approveRepayment approvedAmt liveUntil)
    (hShort : approvedAmt < req.amount + flashFee req.amount req.market.flashloanFeeBps) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  refine poolFlashLoan_fail_of_body_impossible addrs caller env req fun e1 _ _ hCond hRun => ?_
  rw [Bool.and_eq_true] at hCond
  have hPosAmt := (of_decide_eq_true hCond.2).1
  have hFeeNonneg := flashFee_nonneg (Int.le_of_lt hPosAmt) req.market.flashloanFeeBps
  obtain ⟨stPay, stCb, allowed, _, _, _, _, _, ⟨vCb, hCall⟩, _, hAllow, hAllowGe, _⟩ :=
    poolFlashLoanBody_ok_elim hRun
  obtain ⟨stInner, hCbRun, rfl⟩ := flashCallback_unfold hCall
  unfold flashCallbackBody at hCbRun; rw [hCb] at hCbRun
  obtain ⟨⟨⟩, stApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
  have hIn : stApp = stInner := (Prod.mk.inj hCbPure).2; subst hIn
  obtain ⟨_, ⟨store0, hWrite⟩, _⟩ := nestedSacApprove_elim hApp
  obtain ⟨⟨rawQ, hRead, hAmtDec⟩, _⟩ := nestedSacAllowance_elim hAllow
  have hRead' : SacAllowance.read (withContractCtx e1.ctx req.tokenId).storage
      (withContractCtx e1.ctx req.tokenId).time stApp.store
      (StellarAsset.Address.contract req.receiverId).value
      (StellarAsset.Address.contract addrs.poolId).value = .ok rawQ := hRead
  obtain ⟨hRawOr, hFitsRaw⟩ := sacAllowance_read_after_write hWrite hRead'
  have hAllowedEq : allowed = rawQ := by
    unfold StellarAsset.amount StellarAsset.intValue SacContractBalance.decodeSigned128 at hAmtDec
    simp only [Except.ok.injEq] at hAmtDec; rw [← hAmtDec]
    exact BitVec.toInt_ofInt_eq_self (by decide) hFitsRaw.1 hFitsRaw.2
  change req.amount + flashFee req.amount req.market.flashloanFeeBps ≤ allowed at hAllowGe
  rcases hRawOr with rfl | rfl <;> omega

/-- Full reconciliation, SAC conservation & storage isolation for `poolFlashLoanFlow`. -/
theorem poolFlashLoanFlow_reconciliation_and_conservation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : PoolFlashLoanRequest)
    (mOut : PoolMarketState) (fee : Int) (parties : List Auth.ContractId)
    (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hNodup : parties.Nodup) (hPoolIn : addrs.poolId ∈ parties) (hRecvIn : req.receiverId ∈ parties)
    (hFlow : poolFlashLoanFlow addrs caller env req = ok ((mOut, fee), next)) :
    req.market.isFlashloanable = true ∧
    0 < req.amount ∧
    fee = flashFee req.amount req.market.flashloanFeeBps ∧
    0 ≤ fee ∧
    (0 < req.market.flashloanFeeBps → 1 ≤ fee) ∧
    mOut.cash = req.market.cash + fee ∧
    mOut.revenue = req.market.revenue + fee ∧
    (let preBal := sacBalOf req.tokenId env.state.store addrs.poolId
     let afterPayout := preBal - req.amount
     let afterRepayment := preBal + fee
     afterPayout + (req.amount + fee) = afterRepayment ∧
     sacBalOf req.tokenId next.state.store addrs.poolId = afterRepayment) ∧
    sacBalOf req.tokenId next.state.store req.receiverId =
      sacBalOf req.tokenId env.state.store req.receiverId - fee ∧
    sumBalances req.tokenId next.state.store parties =
      sumBalances req.tokenId env.state.store parties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.poolId, [.symbol "flash_loan".toUTF8], StellarAsset.intValue fee, false, true⟩] := by
  unfold poolFlashLoanFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCond := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCond
  have hEnabled : req.market.isFlashloanable = true := hCond.1
  have ⟨hPosAmt, _, hRecvNePool, _⟩ := of_decide_eq_true hCond.2
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  set fFee := flashFee req.amount req.market.flashloanFeeBps
  obtain ⟨stPay, stCb, allowed, stAfterAllow, stAfterPull, s2,
      hPay, hPayBal, ⟨vCb, hCall⟩, hCbBal, hAllow, _, hPull, hPullBal, hSet, _⟩ :=
    poolFlashLoanBody_ok_elim hRun
  subst childSt
  obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
  have hSetPres : ∀ p, sacBalOf req.tokenId s2.store p = sacBalOf req.tokenId stAfterPull.store p := fun p =>
    sacBalOf_eq_of_slot_eq (hSetSlot _ fun hEq => hTok.1 (congrArg SorobanLean.Host.Storage.Slot.contract hEq))
  obtain ⟨_, hAllowStore⟩ := nestedSacAllowance_elim hAllow
  have hPayEff := (nestedSacTransfer_balance_effect hPay).2.2 hRecvNePool.symm
  have hPullEff := (nestedSacTransferFrom_balance_effect hPull).2.2 hRecvNePool
  have hCbSpec :
      sacBalOf req.tokenId stCb.store req.receiverId = sacBalOf req.tokenId stPay.store req.receiverId ∧
      sumBalances req.tokenId stCb.store parties = sumBalances req.tokenId stPay.store parties ∧
      (∀ slot, slot.durability ≠ .temporary →
        (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
        stCb.store slot = stPay.store slot) := by
    obtain ⟨stInner, hCbRun, rfl⟩ := flashCallback_unfold hCall
    unfold flashCallbackBody at hCbRun
    cases hCbKind : req.callback with
    | approveRepayment approvedAmt liveUntil =>
      rw [hCbKind] at hCbRun
      obtain ⟨⟨⟩, stApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
      dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
      have hIn : stApp = stInner := (Prod.mk.inj hCbPure).2; subst hIn
      obtain ⟨_, _, hAppSlot⟩ := nestedSacApprove_elim hApp
      exact ⟨sacBalOf_eq_of_slot_eq (hAppSlot _ (by simp)),
        sumBalances_congr fun p _ => sacBalOf_eq_of_slot_eq (hAppSlot _ (by simp)),
        fun slot hNT _ => hAppSlot slot hNT⟩
    | directPush pushedAmt =>
      rw [hCbKind] at hCbRun
      obtain ⟨⟨⟩, stPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
      dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
      have hIn : stPush = stInner := (Prod.mk.inj hCbPure).2; subst hIn
      have hPushEff := (nestedSacTransfer_balance_effect hPush).2.2 hRecvNePool
      have hPushZero : pushedAmt = 0 := by
        have h1' : sacBalOf req.tokenId stPush.store addrs.poolId =
            sacBalOf req.tokenId stPay.store addrs.poolId + pushedAmt := hPushEff.2.1
        change sacBalOf req.tokenId stPush.store addrs.poolId = _ at hCbBal; omega
      refine ⟨?_, ?_, fun slot hNT hNonSac => nestedSacTransfer_preserves_non_sac_slots hPush slot hNT hNonSac⟩
      · change sacBalOf req.tokenId stPush.store req.receiverId = _
        rw [hPushEff.1, hPushZero]; change sacBalOf req.tokenId stPay.store req.receiverId - 0 = _; omega
      · change sumBalances req.tokenId stPush.store parties = _
        simpa [LedgerState.pushAuthFrame] using nestedSacTransfer_conserves_sum hNodup hRecvIn hPoolIn hPush
  refine ⟨hEnabled, hPosAmt, rfl, flashFee_nonneg (by omega) req.market.flashloanFeeBps,
    fun hBps => flashFee_pos_of_pos_bps (by omega) hBps, rfl, rfl, ⟨by omega, ?_⟩, ?_, ?_,
    fun slot hNT hNonSac hNonMkt => ?_, ⟨s2.events.toList, Events.publish_spec _ _ _ _⟩⟩
  · change sacBalOf req.tokenId s2.store addrs.poolId = _
    rw [hSetPres addrs.poolId, hPullBal]
    change sacBalOf req.tokenId e1.state.store addrs.poolId + fFee = _; rw [requireAuth_preserves_sacBal h1]
  · change sacBalOf req.tokenId s2.store req.receiverId = _
    rw [hSetPres req.receiverId, hPullEff.1, hAllowStore, hCbSpec.1, hPayEff.2.1]
    change sacBalOf req.tokenId e1.state.store req.receiverId + req.amount - (req.amount + fFee) = _
    rw [requireAuth_preserves_sacBal h1]; omega
  · change sumBalances req.tokenId s2.store parties = _
    rw [sumBalances_congr fun p _ => hSetPres p, nestedSacTransferFrom_conserves_sum hNodup hRecvIn hPoolIn hPull,
      hAllowStore, hCbSpec.2.1, nestedSacTransfer_conserves_sum hNodup hPoolIn hRecvIn hPay]
    exact sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p
  · change s2.store slot = env.state.store slot
    rw [hSetSlot slot hNonMkt, nestedSacTransferFrom_preserves_non_sac_slots hPull slot hNT hNonSac,
      hAllowStore, hCbSpec.2.2 slot hNT hNonSac, nestedSacTransfer_preserves_non_sac_slots hPay slot hNT hNonSac]
    exact HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT

/-! ### 3.6b Leveraged Flash Position Flow (`contracts/controller/src/strategies/flash_position.rs`) -/

/-- Request parameters for `flashPositionFlow` (`flash_position.rs:25-35`). -/
structure FlashPositionRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  colTokenId : Auth.ContractId
  receiverId : Auth.ContractId
  amount : Int
  minCollateral : Int
  colDelivered : Int
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat
  debtMarket : PoolMarketState
  colMarket : PoolMarketState
  account : AccountPositionState

/-- Leveraged `flashPositionFlow` (`contracts/controller/src/strategies/flash_position.rs`):
fee-free debt mint + forward, `receiverId.execute_flash_position` callback, measured collateral
deposit ≥ `minCollateral`, open-position + WAD USD health checks, account commit & event. -/
def flashPositionFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : FlashPositionRequest) :
    Result ((AccountPositionState × PoolMarketState × PoolMarketState × Int × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (req.debtMarket.isFlashloanable &&
    decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
      0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  let debtMarket1 : PoolMarketState :=
    { req.debtMarket with cash := req.debtMarket.cash - req.amount, totalBorrowed := req.debtMarket.totalBorrowed + req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "pool_borrow" [StellarAsset.intValue req.amount]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.amount
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMarket1 "pool_flash_borrow" (StellarAsset.intValue req.amount)
  let e3 ← sacTransferOn e2 req.debtTokenId (.contract addrs.controllerId) (.contract req.receiverId) req.amount
  let colBalBefore := sacBalOf req.colTokenId e3.state.store addrs.controllerId
  let resCb ← HostBridge.invokeContract e3 req.receiverId "execute_flash_position"
    [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
     StellarAsset.intValue req.amount, StellarAsset.intValue 0,
     StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
    (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract addrs.controllerId) req.colDelivered; pure .void)
  let colDeposit := sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId - colBalBefore
  let () ← requireCond (decide (req.minCollateral ≤ colDeposit))
  let e5 ← sacTransferOn resCb.2 req.colTokenId (.contract addrs.controllerId) (.contract addrs.poolId) colDeposit
  let colMarket1 : PoolMarketState :=
    { req.colMarket with cash := req.colMarket.cash + colDeposit, totalSupplied := req.colMarket.totalSupplied + colDeposit }
  let e6 ← invokeWriteEmit e5 addrs.poolId "pool_supply" [StellarAsset.intValue colDeposit]
    poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1 "pool_flash_supply" (StellarAsset.intValue colDeposit)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + colDeposit, debt := req.account.debt + req.amount }
  let () ← requireCond (decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt))
  let () ← requireCond (isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  let e7 ← storageSetOn e6 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e8 ← emitEventOn e7 addrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  ok ((nextAccount, debtMarket1, colMarket1, colDeposit, (0 : Int)), e8)

private theorem flashPositionCallback_spec {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {e3 next : EnvState} {req : FlashPositionRequest} {ret : RuntimeVal}
    (hRecvNeCtrl : req.receiverId ≠ addrs.controllerId)
    (hCb : HostBridge.invokeContract e3 req.receiverId "execute_flash_position"
      [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
       StellarAsset.intValue req.amount, StellarAsset.intValue 0,
       StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
      (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract addrs.controllerId) req.colDelivered
          pure RuntimeVal.void) = ok (ret, next)) :
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId e3.state.store addrs.controllerId + req.colDelivered ∧
    (req.debtTokenId ≠ req.colTokenId → ∀ p,
      sacBalOf req.debtTokenId next.state.store p = sacBalOf req.debtTokenId e3.state.store p) ∧
    (∀ parties, parties.Nodup → req.receiverId ∈ parties → addrs.controllerId ∈ parties →
      sumBalances req.colTokenId next.state.store parties = sumBalances req.colTokenId e3.state.store parties) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      next.state.store slot = e3.state.store slot) := by
  obtain ⟨childSt, _, hCbRun, hCbSt⟩ := HostBridge.invokeContract_elim hCb
  obtain ⟨⟨⟩, stTr, hCbTr, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
  have hChEq : stTr = childSt := (Prod.mk.inj hCbPure).2; subst hChEq
  have hCbColEff := (nestedSacTransfer_balance_effect hCbTr).2.2 hRecvNeCtrl
  refine ⟨?_, fun hTokDiff p => ?_, fun parties hNodup hR hC => ?_, fun slot hNT hNonCol => ?_⟩
  · rw [hCbSt]; change sacBalOf req.colTokenId stTr.store addrs.controllerId = _; exact hCbColEff.2.1
  · rw [hCbSt]; exact nestedSacTransfer_preserves_other_token hTokDiff hCbTr p
  · rw [hCbSt]; simpa [LedgerState.pushAuthFrame, LedgerState.popAuthFrame] using
      nestedSacTransfer_conserves_sum hNodup hR hC hCbTr
  · rw [hCbSt]; exact nestedSacTransfer_preserves_non_sac_slots hCbTr slot hNT hNonCol

theorem flashPositionFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : FlashPositionRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (flashPositionFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem flashPositionFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hDisabled : req.debtMarket.isFlashloanable = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionFlow; step_auth; simp [hDisabled]

private theorem flashPosition_prefix_fail (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : FlashPositionRequest)
    (hCont : ∀ (e3 : EnvState) (resCb : RuntimeVal × EnvState),
      req.receiverId ≠ addrs.controllerId →
      sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
        sacBalOf req.colTokenId e3.state.store addrs.controllerId = req.colDelivered →
      (do
        let colDeposit := sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
          sacBalOf req.colTokenId e3.state.store addrs.controllerId
        let () ← requireCond (decide (req.minCollateral ≤ colDeposit))
        let e5 ← sacTransferOn resCb.2 req.colTokenId (.contract addrs.controllerId) (.contract addrs.poolId) colDeposit
        let colMarket1 : PoolMarketState :=
          { req.colMarket with cash := req.colMarket.cash + colDeposit, totalSupplied := req.colMarket.totalSupplied + colDeposit }
        let e6 ← invokeWriteEmit e5 addrs.poolId "pool_supply" [StellarAsset.intValue colDeposit]
          poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMarket1 "pool_flash_supply" (StellarAsset.intValue colDeposit)
        let nextAccount : AccountPositionState :=
          { req.account with collateral := req.account.collateral + colDeposit, debt := req.account.debt + req.amount }
        let () ← requireCond (decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt))
        let () ← requireCond (isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
          req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
        let e7 ← storageSetOn e6 addrs.controllerId controllerAccountCodec req.accountId nextAccount
        let e8 ← emitEventOn e7 addrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
        ok ((nextAccount, { req.debtMarket with cash := req.debtMarket.cash - req.amount, totalBorrowed := req.debtMarket.totalBorrowed + req.amount }, colMarket1, colDeposit, (0 : Int)), e8)) = fail .panic) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionFlow
  apply okOrPanic_bind_fail_panic (okOrPanic_requireAuth env caller); intro e1
  by_cases hCond : (req.debtMarket.isFlashloanable &&
      decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
        0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true
  · rw [hCond, requireCond_true, bind_ok]
    have hRecvNeCtrl : req.receiverId ≠ addrs.controllerId := by
      rw [Bool.and_eq_true] at hCond; exact (of_decide_eq_true hCond.2).2.2.2.1
    step_twe
    apply okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _); intro e3; dsimp only
    rcases okOrPanic_invokeContract e3 req.receiverId "execute_flash_position"
        [caller.value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
         StellarAsset.intValue req.amount, StellarAsset.intValue 0,
         StellarAsset.intValue req.amount, .contractAddress addrs.controllerId]
        (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract addrs.controllerId) req.colDelivered
            pure RuntimeVal.void) with ⟨resCb, hCb⟩ | hCbFail
    · rw [hCb, bind_ok]; obtain ⟨hBal, _⟩ := flashPositionCallback_spec hRecvNeCtrl hCb
      exact hCont e3 resCb hRecvNeCtrl (by omega)
    · rw [hCbFail]; simp
  · rw [Bool.eq_false_iff.mpr hCond]; simp

/-- Insufficient collateral delivery rejection (`flash_position.rs:337-341`). -/
theorem flashPositionFlow_insufficient_collateral_rolls_back (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hShort : req.colDelivered < req.minCollateral) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  refine flashPosition_prefix_fail addrs caller env req fun e3 resCb _ hDep => ?_
  have hFalse : decide (req.minCollateral ≤
      sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
        sacBalOf req.colTokenId e3.state.store addrs.controllerId) = false := by
    rw [hDep]; simp only [decide_eq_false_iff_not]; omega
  simp [hFalse]

/-- Post-finalization WAD USD health enforcement (`strategy_finalize` in `flash_position.rs:153`). -/
theorem flashPositionFlow_unhealthy_post_position_rolls_back (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hUnhealthy : isHealthyUsdWad
      (req.account.collateral + req.colDelivered) (req.account.debt + req.amount)
      req.account.ltvBps req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  refine flashPosition_prefix_fail addrs caller env req fun e3 resCb _ hDep => ?_
  rw [hDep]; step_cond; step_sac; step_we; step_cond; simp [hUnhealthy]

/-- Full accounting, conservation & storage isolation for leveraged `flashPositionFlow`. -/
theorem flashPositionFlow_accounting_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : FlashPositionRequest)
    (aOut : AccountPositionState) (debtMktOut colMktOut : PoolMarketState)
    (colDeposit fee : Int) (parties : List Auth.ContractId)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hNodup : parties.Nodup)
    (hPoolIn : addrs.poolId ∈ parties) (hCtrlIn : addrs.controllerId ∈ parties)
    (hRecvIn : req.receiverId ∈ parties)
    (hFlow : flashPositionFlow addrs caller env req =
      ok ((aOut, debtMktOut, colMktOut, colDeposit, fee), next)) :
    req.debtMarket.isFlashloanable = true ∧
    0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
    fee = 0 ∧
    debtMktOut.cash = req.debtMarket.cash - req.amount ∧
    debtMktOut.totalBorrowed = req.debtMarket.totalBorrowed + req.amount ∧
    debtMktOut.revenue = req.debtMarket.revenue ∧
    colDeposit = req.colDelivered ∧
    req.minCollateral ≤ colDeposit ∧ 0 < colDeposit ∧
    colMktOut.cash = req.colMarket.cash + colDeposit ∧
    colMktOut.totalSupplied = req.colMarket.totalSupplied + colDeposit ∧
    colMktOut.revenue = req.colMarket.revenue ∧
    aOut.debt = req.account.debt + req.amount ∧
    aOut.collateral = req.account.collateral + colDeposit ∧
    0 < aOut.debt ∧ 0 < aOut.collateral ∧
    isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sumBalances req.debtTokenId next.state.store parties =
      sumBalances req.debtTokenId env.state.store parties ∧
    sumBalances req.colTokenId next.state.store parties =
      sumBalances req.colTokenId env.state.store parties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.debtTokenId, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.colTokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.debtTokenId⟩⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.colTokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "flash_position".toUTF8], StellarAsset.intValue 0, false, true⟩] := by
  unfold flashPositionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCond := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCond
  have hEnabled : req.debtMarket.isFlashloanable = true := hCond.1
  have ⟨hPosAmt, hLeCash, _, hRecvNeCtrl, hPosMinCol, _, _⟩ := of_decide_eq_true hCond.2
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨resCb, hCb, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hMinOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hOpenOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHfOk, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hPoolNeCtrl := dist_PC hDist
  obtain ⟨_, _, _, h2Eff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h2
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hRecvNeCtrl.symm
  obtain ⟨hCbBalCtrl, hCbDebtPres, hCbColSum, hCbSlot⟩ := flashPositionCallback_spec hRecvNeCtrl hCb
  have hDepositEq : sacBalOf req.colTokenId resCb.2.state.store addrs.controllerId -
      sacBalOf req.colTokenId e3.state.store addrs.controllerId = req.colDelivered := by omega
  have hMinMet := of_decide_eq_true (requireCond_eq_ok hMinOk)
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 hPoolNeCtrl.symm
  obtain ⟨_, h6Slot, h6Tok, _⟩ := invokeWriteEmit_spec h6
  have ⟨hColPos, hDebtPos⟩ := of_decide_eq_true (requireCond_eq_ok hOpenOk)
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h7 h8
  have hCtrlDebt : sacBalOf req.debtTokenId e8.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId := by
    rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.controllerId, h6Tok req.debtTokenId hDebtTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokDiff h5 addrs.controllerId, hCbDebtPres hTokDiff addrs.controllerId,
      h3Eff.1, (h2Eff hPoolNeCtrl).2.1, requireAuth_preserves_sacBal h1 req.debtTokenId addrs.controllerId]; omega
  have hCtrlCol : sacBalOf req.colTokenId e8.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId := by
    rw [hTailBal req.colTokenId hColTok.2.1 addrs.controllerId, h6Tok req.colTokenId hColTok.1 addrs.controllerId,
      h5Eff.1, hCbBalCtrl, sacTransferOn_preserves_other_token hTokDiff.symm h3 addrs.controllerId,
      h2Other req.colTokenId hTokDiff.symm hColTok.1 addrs.controllerId,
      requireAuth_preserves_sacBal h1 req.colTokenId addrs.controllerId]; omega
  have hDebtSum : sumBalances req.debtTokenId e8.state.store parties =
      sumBalances req.debtTokenId env.state.store parties := by
    rw [sumBalances_congr fun p _ => hTailBal req.debtTokenId hDebtTok.2.1 p,
      sumBalances_congr fun p _ => h6Tok req.debtTokenId hDebtTok.1 p,
      sacTransferOn_preserves_other_token_sum hTokDiff h5, sumBalances_congr fun p _ => hCbDebtPres hTokDiff p,
      sacTransferOn_conserves_sum hNodup hCtrlIn hRecvIn h3, h2Sum parties hNodup hPoolIn hCtrlIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
  have hColSum : sumBalances req.colTokenId e8.state.store parties =
      sumBalances req.colTokenId env.state.store parties := by
    rw [sumBalances_congr fun p _ => hTailBal req.colTokenId hColTok.2.1 p,
      sumBalances_congr fun p _ => h6Tok req.colTokenId hColTok.1 p,
      sacTransferOn_conserves_sum hNodup hCtrlIn hPoolIn h5, hCbColSum parties hNodup hRecvIn hCtrlIn,
      sacTransferOn_preserves_other_token_sum hTokDiff.symm h3,
      sumBalances_congr fun p _ => h2Other req.colTokenId hTokDiff.symm hColTok.1 p,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]
  refine ⟨hEnabled, hPosAmt, hLeCash, rfl, rfl, rfl, rfl,
    hDepositEq, hMinMet, by omega, rfl, rfl, rfl, rfl, rfl,
    hDebtPos, hColPos, requireCond_eq_ok hHfOk, hCtrlDebt, hCtrlCol, hDebtSum, hColSum,
    fun slot hNT hND hNC hNP1 hNP2 hNCtrl => ?_, hTailEv⟩
  rw [hTailSlot slot hNCtrl, h6Slot slot hNP2, sacTransferOn_preserves_non_sac_slots h5 slot hNT hNC,
    hCbSlot slot hNT hNC, sacTransferOn_preserves_non_sac_slots h3 slot hNT hND,
    h2Slot slot hNT hND hNP1, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-! ### 3.7 DeFindex Strategy Adapter (`contracts/defindex-strategy/src/lib.rs`) -/

structure DeFindexDepositRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  market : PoolMarketState
  account : AccountPositionState

/-- DeFindex `deposit`: forwards vault tokens to Pool, updates market/account & maps `VaultAccount(vault) ↦ accountId`. -/
def defindexDepositFlow (addrs : ProtocolAddrs) (vault : StellarAsset.Address)
    (env : EnvState) (req : DeFindexDepositRequest) : Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env vault
  let () ← requireCond (decide (0 < req.amount))
  let e2 ← sacTransferOn e1 req.tokenId vault (.contract addrs.defindexId) req.amount
  let e3 ← invokeTransferWriteEmit e2 addrs.defindexId "forward_deposit" [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.defindexId) (.contract addrs.poolId) req.amount
    vaultAccountCodec vault req.accountId "defindex_deposit" (StellarAsset.intValue req.amount)
  let nextMarket : PoolMarketState := { req.market with cash := req.market.cash + req.amount, totalSupplied := req.market.totalSupplied + req.amount }
  let e4 ← invokeWriteEmit e3 addrs.poolId "supply" [StellarAsset.intValue req.amount]
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket "pool_supply" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState := { req.account with collateral := req.account.collateral + req.amount }
  let e5 ← storageSetOn e4 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  ok ((nextMarket, nextAccount), e5)

theorem defindexDepositFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (vault : SourceAccountAuth.Account) (env : EnvState) (req : DeFindexDepositRequest)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : vault ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexDepositFlow addrs (.account vault)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back vault env req _ noSigned nonempty wrong

theorem defindexDepositFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : DeFindexDepositRequest) (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : defindexDepositFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    0 < req.amount ∧ mOut.cash = req.market.cash + req.amount ∧ aOut.collateral = req.account.collateral + req.amount ∧
    sumBalances req.tokenId next.state.store addrs.allParties = sumBalances req.tokenId env.state.store addrs.allParties ∧
    sacBalOf req.tokenId next.state.store addrs.defindexId = sacBalOf req.tokenId env.state.store addrs.defindexId ∧
    sacBalOf req.tokenId next.state.store addrs.poolId = sacBalOf req.tokenId env.state.store addrs.poolId + req.amount ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey (.contract addrs.userId)⟩ →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hPos, hFlow⟩ := result_bind_ok hFlow
  have hAmtPos : 0 < req.amount := of_decide_eq_true (requireCond_eq_ok hPos)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have hU6 : addrs.userId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  have hP6 : addrs.poolId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  have hD6 : addrs.defindexId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  obtain ⟨_, _, _, h3Diff, h3Sum, _, h3Slot, _⟩ := invokeTransferWriteEmit_spec hTok.2.2.2 h3
  obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UD hDist)
  refine ⟨hAmtPos, rfl, rfl, ?_, ?_, ?_, fun slot hNT hNonSac hNonDef hNonPool hNonCtrl => ?_⟩
  · rw [sumBalances_congr fun p _ => storageSetOn_preserves_sacBal hTok.2.1.symm h5 p,
      sumBalances_congr fun p _ => h4Tok req.tokenId hTok.1 p, h3Sum addrs.allParties hDist hD6 hP6,
      sacTransferOn_conserves_sum hDist hU6 hD6 h2, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.defindexId,
      h4Tok req.tokenId hTok.1 addrs.defindexId, (h3Diff (dist_DP hDist)).1, h2Eff.2.1, requireAuth_preserves_sacBal h1]; omega
  · rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.poolId,
      h4Tok req.tokenId hTok.1 addrs.poolId, (h3Diff (dist_DP hDist)).2.1,
      h2Eff.2.2 addrs.poolId (dist_UP hDist).symm (dist_DP hDist).symm, requireAuth_preserves_sacBal h1]
  · rw [storageSetOn_preserves_other_slots h5 slot hNonCtrl, h4Slot slot hNonPool, h3Slot slot hNT hNonSac hNonDef,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-- Multi-vault isolation for `defindexDepositFlow`. -/
theorem defindexDepositFlow_multi_vault_isolation (addrs : ProtocolAddrs)
    (vault₁ vault₂ : StellarAsset.Address) (env next : EnvState) (req : DeFindexDepositRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId) (hVaultNe : vault₂ ≠ vault₁)
    (hFlow : defindexDepositFlow addrs vault₁ env req = ok ((mOut, aOut), next)) :
    SorobanLean.Host.Storage.valueAt next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ =
      some (vaultAccountCodec.encodeValue req.accountId) ∧
    next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨h3Val, h3Slot⟩ := invokeTransferWriteEmit_writes_value h3; obtain ⟨_, h4Slot, _, _⟩ := invokeWriteEmit_spec h4
  have hKeyNe : vaultAccountCodec.encodeKey vault₂ ≠ vaultAccountCodec.encodeKey vault₁ :=
    fun hEq => hVaultNe (vaultAccountCodec_encodeKey_injective hEq)
  have hSlotNeCtrl : ∀ v : StellarAsset.Address,
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ :=
    fun v hEq => dist_DC hDist (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hSlotNePool : ∀ v : StellarAsset.Address,
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ :=
    fun v hEq => dist_DP hDist (congrArg SorobanLean.Host.Storage.Slot.contract hEq)
  have hSlotNeSac : ∀ (v : StellarAsset.Address) (owner : Auth.ContractId),
      (⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩ :=
    fun v owner hEq => hTok.2.2.2 (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm
  constructor
  · unfold SorobanLean.Host.Storage.valueAt; rw [storageSetOn_preserves_other_slots h5 _ (hSlotNeCtrl vault₁), h4Slot _ (hSlotNePool vault₁)]; exact h3Val
  · rw [storageSetOn_preserves_other_slots h5 _ (hSlotNeCtrl vault₂), h4Slot _ (hSlotNePool vault₂),
      h3Slot _ (by simp) (hSlotNeSac vault₂) (fun hEq => hKeyNe (congrArg SorobanLean.Host.Storage.Slot.key hEq)),
      sacTransferOn_preserves_non_sac_slots h2 _ (by simp) (hSlotNeSac vault₂), HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]

structure DeFindexWithdrawRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  amount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

/-- DeFindex `withdraw`: withdraws from Pool, checks LTV solvency, clears `VaultAccount` on full exit. -/
def defindexWithdrawFlow (addrs : ProtocolAddrs) (vault : StellarAsset.Address)
    (env : EnvState) (req : DeFindexWithdrawRequest) : Result ((PoolMarketState × AccountPositionState × Bool) × EnvState) := do
  let e1 ← HostBridge.requireAuth env vault
  let () ← requireCond (decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash))
  let nextMarket : PoolMarketState := { req.market with cash := req.market.cash - req.amount, totalSupplied := req.market.totalSupplied - req.amount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw" [StellarAsset.intValue req.amount]
    req.tokenId (.contract addrs.poolId) (.contract req.recipient) req.amount
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket "pool_withdraw" (StellarAsset.intValue req.amount)
  let nextAccount : AccountPositionState := { req.account with collateral := req.account.collateral - req.amount }
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let isFull := decide (req.amount = req.account.collateral)
  let e4 ← if isFull then storageRemoveOn e3 addrs.defindexId vaultAccountCodec vault else ok e3
  let e5 ← emitEventOn e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  ok ((nextMarket, nextAccount, isFull), e5)

theorem defindexWithdrawFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (vault : SourceAccountAuth.Account) (env : EnvState) (req : DeFindexWithdrawRequest)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : vault ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexWithdrawFlow addrs (.account vault)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back vault env req _ noSigned nonempty wrong

theorem defindexWithdrawFlow_insufficient_balance_rollback (addrs : ProtocolAddrs)
    (vault : StellarAsset.Address) (env : EnvState) (req : DeFindexWithdrawRequest) (hOver : req.amount > req.account.collateral) :
    HostBridge.runAtomic (defindexWithdrawFlow addrs vault) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold defindexWithdrawFlow; step_auth
  have hF : decide (0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ req.amount ≤ req.market.cash) = false := by simp; omega
  simp [hF]

theorem defindexWithdrawFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (vault : StellarAsset.Address) (env next : EnvState) (req : DeFindexWithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (isFull : Bool)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId) (hRecIn : req.recipient ∈ addrs.allParties)
    (hFlow : defindexWithdrawFlow addrs vault env req = ok ((mOut, aOut, isFull), next)) :
    0 < req.amount ∧ req.amount ≤ req.account.collateral ∧ aOut.isHealthyLtv = true ∧ (isFull = true → aOut.collateral = 0) ∧
    sumBalances req.tokenId next.state.store addrs.allParties = sumBalances req.tokenId env.state.store addrs.allParties ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault⟩ → next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++ [⟨addrs.defindexId, [.symbol "defindex_withdraw".toUTF8], StellarAsset.intValue req.amount, false, true⟩] := by
  unfold defindexWithdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPos, hLeCol, _⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hH, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hP6 : addrs.poolId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e5', h5Eq, _, h5Store, h5Ev⟩ := emitEventOn_spec e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have h4Pres : (∀ p, sacBalOf req.tokenId e4.state.store p = sacBalOf req.tokenId e3.state.store p) ∧
      (∀ slot, slot ≠ ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault⟩ → e4.state.store slot = e3.state.store slot) := by
    by_cases hFull : decide (req.amount = req.account.collateral) = true
    · simp only [hFull, ↓reduceIte] at h4
      exact ⟨fun p => storageRemoveOn_preserves_sacBal hTok.2.2.2.symm h4 p, fun slot hNe => storageRemoveOn_preserves_other_slots h4 slot hNe⟩
    · simp only [ite_eq_right hFull, ok.injEq] at h4; subst h4; exact ⟨fun _ => rfl, fun _ _ => rfl⟩
  refine ⟨hPos, hLeCol, requireCond_eq_ok hH, fun hFull => ?_, ?_, fun slot hNT hNonSac hNonPool hNonCtrl hNonDef => ?_, ⟨e4.state.events.toList, h5Ev⟩⟩
  · have hEq := of_decide_eq_true hFull; dsimp only; omega
  · rw [h5Store, sumBalances_congr fun p _ => h4Pres.1 p, sumBalances_congr fun p _ => storageSetOn_preserves_sacBal hTok.2.1.symm h3 p,
      h2Sum addrs.allParties hDist hP6 hRecIn, sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · rw [h5Store, h4Pres.2 slot hNonDef, storageSetOn_preserves_other_slots h3 slot hNonCtrl,
      h2Slot slot hNT hNonSac hNonPool, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-- Multi-vault isolation for `defindexWithdrawFlow`. -/
theorem defindexWithdrawFlow_multi_vault_isolation (addrs : ProtocolAddrs)
    (vault₁ vault₂ : StellarAsset.Address) (env next : EnvState) (req : DeFindexWithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (isFull : Bool)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId) (hVaultNe : vault₂ ≠ vault₁)
    (hFlow : defindexWithdrawFlow addrs vault₁ env req = ok ((mOut, aOut, isFull), next)) :
    (isFull = true → next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ = none) ∧
    (isFull = false → next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩) ∧
    next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ := by
  unfold defindexWithdrawFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, _, _, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e5', h5Eq, _, h5Store, _⟩ := emitEventOn_spec e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue req.amount)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hKeyNe : vaultAccountCodec.encodeKey vault₂ ≠ vaultAccountCodec.encodeKey vault₁ :=
    fun hEq => hVaultNe (vaultAccountCodec_encodeKey_injective hEq)
  have hSlotPresE3 : ∀ v : StellarAsset.Address,
      e3.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ =
        env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ := fun v => by
    rw [storageSetOn_preserves_other_slots h3 _ (fun hEq => dist_DC hDist (congrArg SorobanLean.Host.Storage.Slot.contract hEq)),
      h2Slot _ (by simp) (fun _ hEq => hTok.2.2.2 (congrArg SorobanLean.Host.Storage.Slot.contract hEq).symm)
        (fun hEq => dist_DP hDist (congrArg SorobanLean.Host.Storage.Slot.contract hEq)),
      HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]
  by_cases hFull : decide (req.amount = req.account.collateral) = true
  · simp only [hFull, ↓reduceIte] at h4
    refine ⟨fun _ => by rw [h5Store]; exact storageRemoveOn_clears_slot h4,
      fun hF => Bool.noConfusion (hFull.symm.trans hF), ?_⟩
    rw [h5Store, storageRemoveOn_preserves_other_slots h4 _ (fun hEqK => hKeyNe (congrArg SorobanLean.Host.Storage.Slot.key hEqK))]
    exact hSlotPresE3 vault₂
  · have hFullFalse : decide (req.amount = req.account.collateral) = false := Bool.eq_false_iff.mpr hFull
    simp only [hFullFalse, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4
    exact ⟨fun hT => Bool.noConfusion (hT.symm.trans hFullFalse), fun _ => h5Store ▸ hSlotPresE3 vault₁, h5Store ▸ hSlotPresE3 vault₂⟩

/-- DeFindex `harvest`: rescales RAY `supplyIndex` to 12-decimal PPS via floor division, moves zero tokens. -/
def defindexHarvestFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (supplyIndex : Int) : Result (Int × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 ≤ supplyIndex))
  let pps := supplyIndex / PPS_SCALE
  let e2 ← emitEventOn e1 addrs.defindexId [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
    (.vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue pps])
  ok (pps, e2)

theorem defindexHarvestFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (supplyIndex : Int)
    (noSigned : env.state.signedAuthorization = none) (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (defindexHarvestFlow addrs (.account caller)) env supplyIndex = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env supplyIndex _ noSigned nonempty wrong

theorem defindexHarvestFlow_zero_transfer_and_pps_floor (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (supplyIndex pps : Int)
    (hFlow : defindexHarvestFlow addrs caller env supplyIndex = ok (pps, next)) :
    0 ≤ supplyIndex ∧ 0 ≤ pps ∧ FixedPoint.Spec.IsFloor supplyIndex PPS_SCALE pps ∧
    (∀ tok p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p) ∧
    (∀ slot, slot.durability ≠ .temporary → next.state.store slot = env.state.store slot) ∧
    next.state.events.toList = env.state.events.toList ++
      [⟨addrs.defindexId, [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8],
        .vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue pps], false, true⟩] := by
  unfold defindexHarvestFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hNonneg := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hRet⟩ := result_bind_ok hFlow; simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨e2', h2Eq, _, h2Store, h2Ev⟩ := emitEventOn_spec e1 addrs.defindexId
    [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
    (.vector [caller.value, StellarAsset.intValue 0, StellarAsset.intValue (supplyIndex / PPS_SCALE)])
  rw [h2Eq] at h2; simp only [ok.injEq] at h2; subst e2'
  obtain ⟨hEv1, _⟩ := HostBridge.requireAuth_preserves_non_nonce_slots_and_events h1
  have hFloor : FixedPoint.Spec.IsFloor supplyIndex PPS_SCALE (supplyIndex / PPS_SCALE) := by
    unfold FixedPoint.Spec.IsFloor PPS_SCALE; rw [ite_eq_left (by decide)]; omega
  refine ⟨hNonneg, Int.ediv_nonneg hNonneg (by decide), hFloor,
    fun tok p => by rw [h2Store, requireAuth_preserves_sacBal h1],
    fun slot hNT => by rw [h2Store, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT], by rw [h2Ev, hEv1]⟩

end Strategies

/-! ## 4. Concrete Non-Vacuity Witnesses -/

section NonVacuity

private def wUser : Auth.ContractId := 1#256
private def wPool : Auth.ContractId := 2#256
private def wCtrl : Auth.ContractId := 3#256
private def wSwap : Auth.ContractId := 4#256
private def wFeeR : Auth.ContractId := 5#256
private def wDefx : Auth.ContractId := 6#256
private def wTokA : Auth.ContractId := 10#256
private def wTokB : Auth.ContractId := 11#256

private def wAddrs : ProtocolAddrs := ⟨wUser, wPool, wCtrl, wSwap, wFeeR, wDefx⟩
private def wTime : SorobanLean.Host.Storage.LedgerTime := { sequence := 100, maxLiveUntil := 6311999 }

private def wCtx (cid : Auth.ContractId) : LedgerState.Context :=
  { storage := ⟨cid, fun _ => some .readWrite, 100, 100⟩, time := wTime, source := wUser,
    ttlContext := ⟨(), fun _ => some .readWrite, 100, 100⟩, signedAuthorization := none }

private def wContractTtl : ContractTtl.State := fun slot =>
  if slot = ContractTtl.slot (.instance wTokA) ∨ slot = ContractTtl.slot (.instance wTokB) then some ⟨.instance .stellarAsset, some 600000⟩ else none

private def wInitBal (owner : Auth.ContractId) : Int :=
  if owner = wUser then 10000 else if owner = wPool then 50000 else if owner = wSwap then 50000 else 0

private def wStore : LedgerState.Store := fun slot =>
  if slot.contract = wTokA ∨ slot.contract = wTokB then
    if slot.durability = .instance ∧ slot.key = SacMetadata.assetKey then some ⟨SacMetadata.encodeAsset .native, none⟩
    else if slot.durability = .instance ∧ slot.key = SacMetadata.metadataKey then some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wUser then some ⟨SacContractBalance.encode ⟨wInitBal wUser, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wPool then some ⟨SacContractBalance.encode ⟨wInitBal wPool, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wCtrl then some ⟨SacContractBalance.encode ⟨wInitBal wCtrl, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wSwap then some ⟨SacContractBalance.encode ⟨wInitBal wSwap, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wFeeR then some ⟨SacContractBalance.encode ⟨wInitBal wFeeR, true, false⟩, some 600000⟩
    else if slot.durability = .persistent ∧ slot.key = SacContractBalance.key wDefx then some ⟨SacContractBalance.encode ⟨wInitBal wDefx, true, false⟩, some 600000⟩
    else none
  else none

private def wAuthWithGrants (currentCid invokerCid : Auth.ContractId) (func : String) (grants : List (Auth.Tree RuntimeVal)) : SourceAccountAuth.State :=
  ({ source := wUser, frames := [⟨invokerCid, "caller", []⟩], trackers := [],
     invokerTrackers := grants.map (InvokerAuth.Tracker.start invokerCid) } : SourceAccountAuth.State).pushFrame ⟨currentCid, func, []⟩

private def wEnv (currentCid invokerCid : Auth.ContractId) (func : String) (grants : List (Auth.Tree RuntimeVal)) : EnvState :=
  { ctx := wCtx currentCid, state := { store := wStore, auth := wAuthWithGrants currentCid invokerCid func grants, contractTtl := wContractTtl, events := #[], signedAuthorization := none } }

private def wTransferGrant (tok src dst : Auth.ContractId) (amt : Int) : Auth.Tree RuntimeVal :=
  .node ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩ []

private def wMarket : PoolMarketState :=
  { cash := 50000, totalSupplied := 50000, totalBorrowed := 0, revenue := 0,
    supplyIndex := 105 * 10^25, borrowIndex := 10^27, flashloanFeeBps := 50, isFlashloanable := true }

private def wAccount : AccountPositionState :=
  { owner := wUser, collateral := 0, debt := 0, collateralAlt := 0, debtAlt := 0,
    ltvBps := 7500, ltBps := 8000, colPrice := 1, debtPrice := 1, colAltPrice := 1, debtAltPrice := 1 }

private theorem wAddrs_distinct : wAddrs.Distinct := by
  unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties wAddrs wUser wPool wCtrl wSwap wFeeR wDefx
  decide

private theorem wTokA_disjoint : TokenDisjointFromContracts wAddrs wTokA := by
  unfold TokenDisjointFromContracts wAddrs wTokA wPool wCtrl wSwap wDefx; decide

private theorem wTokB_disjoint : TokenDisjointFromContracts wAddrs wTokB := by
  unfold TokenDisjointFromContracts wAddrs wTokB wPool wCtrl wSwap wDefx; decide

local macro "w_party" : tactic => `(tactic| simp [ProtocolAddrs.allParties, wAddrs])
local macro "w_fits" : tactic =>
  `(tactic| (simp only [updateBal, wInitBal, SacContractBalance.Fits, wUser, wPool, wCtrl, wSwap, wFeeR, wDefx]; decide))

private theorem wCtx_permissive (cid tok : Auth.ContractId) :
    PermissiveCtx (withContractCtx (wCtx cid) tok) tok 600000 :=
  ⟨rfl, fun _ => rfl, fun _ => rfl, by show wTime.sequence.toNat + 501120 < (600000 : UInt32).toNat; unfold wTime; decide⟩

private theorem assetKey_ne_metadataKey : SacMetadata.assetKey ≠ SacMetadata.metadataKey := by
  simp [SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue]

private theorem wStore_sacSlot (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (owner : Auth.ContractId) (hOwn : owner = wUser ∨ owner = wPool ∨ owner = wCtrl ∨ owner = wSwap ∨ owner = wFeeR ∨ owner = wDefx) :
    wStore ⟨tok, .persistent, SacContractBalance.key owner⟩ =
      some ⟨SacContractBalance.encode ⟨wInitBal owner, true, false⟩, some 600000⟩ ∧ SacContractBalance.Fits (wInitBal owner) := by
  have hKeyNe : ∀ a b : Auth.ContractId, a ≠ b → SacContractBalance.key a ≠ SacContractBalance.key b :=
    fun a b hNe hEq => hNe (SacContractBalance.key_injective hEq)
  refine ⟨?_, by rcases hOwn with rfl | rfl | rfl | rfl | rfl | rfl <;> w_fits⟩
  rcases hOwn with rfl | rfl | rfl | rfl | rfl | rfl <;> simp [wStore, hTok,
    hKeyNe wPool wUser (by decide), hKeyNe wCtrl wUser (by decide), hKeyNe wCtrl wPool (by decide),
    hKeyNe wSwap wUser (by decide), hKeyNe wSwap wPool (by decide), hKeyNe wSwap wCtrl (by decide),
    hKeyNe wFeeR wUser (by decide), hKeyNe wFeeR wPool (by decide), hKeyNe wFeeR wCtrl (by decide),
    hKeyNe wFeeR wSwap (by decide), hKeyNe wDefx wUser (by decide), hKeyNe wDefx wPool (by decide),
    hKeyNe wDefx wCtrl (by decide), hKeyNe wDefx wSwap (by decide), hKeyNe wDefx wFeeR (by decide)]

private theorem wStore_sacBal_tok (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (owner : Auth.ContractId) (hOwn : owner = wUser ∨ owner = wPool ∨ owner = wCtrl ∨ owner = wSwap ∨ owner = wFeeR ∨ owner = wDefx) :
    sacBalOf tok wStore owner = wInitBal owner := by
  obtain ⟨hSlot, hFits⟩ := wStore_sacSlot tok hTok owner hOwn
  have hVal : SorobanLean.Host.Storage.valueAt wStore ⟨tok, .persistent, SacContractBalance.key owner⟩ =
      some (SacContractBalance.encode ⟨wInitBal owner, true, false⟩) := by simp [SorobanLean.Host.Storage.valueAt, hSlot]
  simp [sacBalOf, hVal, SacContractBalance.decode_encode ⟨wInitBal owner, true, false⟩ hFits]

private theorem wStore_wellFormed (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (st : LedgerState.State) (hNoS : st.signedAuthorization = none) (hStore : st.store = wStore) (hTtl : st.contractTtl = wContractTtl) :
    WellFormedSacToken tok wAddrs.allParties 600000 st wInitBal :=
  ⟨hNoS, by rw [hTtl]; rcases hTok with rfl | rfl <;> simp [wContractTtl],
   fun cid ref => by
     rw [hStore]
     by_cases hC : cid = wTokA ∨ cid = wTokB
     · simp [wStore, hC, SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue, SacContractBalance.key]
     · simp [wStore, hC],
   fun ref => by rw [hTtl]; simp [wContractTtl, ContractTtl.slot],
   by rw [hStore]; rcases hTok with rfl | rfl <;> simp [wStore],
   by rw [hStore]; rcases hTok with rfl | rfl <;> simp [wStore, assetKey_ne_metadataKey.symm],
   fun owner hIn => by
     have hOwn : owner = wUser ∨ owner = wPool ∨ owner = wCtrl ∨ owner = wSwap ∨ owner = wFeeR ∨ owner = wDefx := by
       simpa [ProtocolAddrs.allParties, wAddrs] using hIn
     rw [hStore]; exact wStore_sacSlot tok hTok owner hOwn⟩

/-- Witness 1: `controllerSupplyFlow` succeeds on `EnvState` with 5-party SAC conservation & 0 stranded balance. -/
theorem controller_pool_supply_nonvacuous :
    let env := wEnv wCtrl wUser "supply" [wTransferGrant wTokB wUser wPool 1000]
    let req : SupplyRequest := { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000, market := wMarket, account := wAccount }
    ∃ mOut aOut next,
      controllerSupplyFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧ mOut.cash = 51000 ∧ aOut.collateral = 1000 ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties = sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokB next.state.store wPool = 51000 ∧ sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have hWf0 := wStore_wellFormed wTokB (Or.inr rfl) env.state rfl rfl rfl
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  obtain ⟨e2, h2, h2Ctx, _, h2Auth, _, h2NoS, _⟩ :=
    sacTransferOn_grant_ok wUser wPool 1000 (wCtx_permissive wCtrl wTokB) hWf0
      rfl rfl (by decide) (by decide) (wTransferGrant wTokB wUser wPool 1000) rfl rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨e3, h3, h3Ctx, _, _, _, _, _⟩ :=
    invokeWriteEmit_ok e2 wPool "supply" [StellarAsset.intValue 1000]
      poolMarketCodec ⟨1, wTokB⟩ { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
      "pool_supply" (StellarAsset.intValue 1000)
      (by rw [h2Ctx]; exact fun _ => rfl) h2NoS (by rw [h2Auth]; rfl)
      (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending]) (fun _ => by simp [poolMarketCodec])
  obtain ⟨e4, h4, _, _, _, _, _⟩ :=
    storageSetOn_ok e3 wCtrl controllerAccountCodec 1 { wAccount with collateral := wAccount.collateral + 1000 }
      (by rw [h3Ctx, h2Ctx]; exact fun _ => rfl)
  obtain ⟨e5, h5, _, _, _⟩ := emitEventOn_spec e4 wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000)
  have hFlow : controllerSupplyFlow wAddrs (.contract wUser) env req =
      ok (({ wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 },
           { wAccount with collateral := wAccount.collateral + 1000 }), e5) := by
    unfold controllerSupplyFlow; have hPos : decide ((0 : Int) < 1000) = true := by decide
    simp only [req, wAddrs, hAuth, hPos, requireCond_true, h2, h3, h4, h5, bind_ok]
  have hSpec := controllerSupplyFlow_conservation_and_isolation wAddrs env e5 req _ _ wAddrs_distinct wTokB_disjoint hFlow
  have hBalPool0 : sacBalOf wTokB env.state.store wPool = 50000 := by
    simpa [env, wEnv, wInitBal, wUser, wPool] using wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))
  have hBalCtrl0 : sacBalOf wTokB env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  refine ⟨_, _, e5, hFlow, by unfold wMarket; rfl, by unfold wAccount; rfl, hSpec.2.2.2.1, ?_, ?_⟩
  · have hP := hSpec.2.2.2.2.1; simp only [wAddrs, req] at hP; omega
  · have hC := hSpec.2.2.2.2.2.1; simp only [wAddrs, req] at hC; omega

private theorem wMockSwap_multiply_ok (e4 : EnvState) (usedUser : InvokerAuth.Tracker)
    (hCtx : e4.ctx = wCtx wCtrl) (hNoS : e4.state.signedAuthorization = none)
    (hFrames : e4.state.auth.frames = ⟨wCtrl, "multiply", []⟩ :: [⟨wUser, "caller", []⟩])
    (hTrackers : e4.state.auth.invokerTrackers =
      [usedUser, InvokerAuth.Tracker.start wCtrl (wTransferGrant wTokA wCtrl wSwap 2000)])
    (hUsedGrantor : usedUser.grantor = wUser) (hUsedPend : usedUser.pending = false)
    (hUsedPopPush : ∀ f, (usedUser.push f).pop = usedUser)
    (hWfA : WellFormedSacToken wTokA wAddrs.allParties 600000 e4.state (updateBal wInitBal wPool wCtrl 2000))
    (hWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 e4.state (updateBal wInitBal wUser wCtrl 1000)) :
    let swapReq : SwapRequest :=
      { trader := wCtrl, recipient := wCtrl, tokenIn := wTokA, tokenOut := wTokB,
        amountIn := 2000, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0 }
    ∃ e5, mockSwapAggregatorExecute wAddrs e4 swapReq = ok ((10, 2000), e5) ∧
      e5.ctx = wCtx wCtrl ∧
      WellFormedSacToken wTokB wAddrs.allParties 600000 e5.state
        (updateBal (updateBal wInitBal wUser wCtrl 1000) wSwap wCtrl 2000) ∧
      e5.state.auth = { e4.state.auth with invokerTrackers := [usedUser] } ∧
      e5.state.signedAuthorization = none := by
  intro swapReq
  let swapInv : Auth.Invocation RuntimeVal :=
    ⟨wSwap, "execute_strategy", [StellarAsset.intValue 2000, StellarAsset.intValue 1900]⟩
  let swapEntered := LedgerState.pushAuthFrame swapInv e4.state
  have hSwapNoS : swapEntered.signedAuthorization = none := by simp [swapEntered, LedgerState.pushAuthFrame, hNoS]
  have hSwapFrames : swapEntered.auth.frames = swapInv :: ⟨wCtrl, "multiply", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  have hSwapTrackers : swapEntered.auth.invokerTrackers =
      [usedUser.push swapInv] ++
      [⟨wCtrl, { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [], frames := [⟨swapInv, none⟩] }⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.Tracker.start, hTrackers]
  have hSwWfA0 : WellFormedSacToken wTokA wAddrs.allParties 600000 swapEntered (updateBal wInitBal wPool wCtrl 2000) := by
    simpa [swapEntered, LedgerState.pushAuthFrame, hNoS] using hWfA.withAuth (e4.state.auth.pushFrame swapInv)
  obtain ⟨sw1, hSw1, hSw1WfA, hSw1Auth, hSw1Ttl, hSw1NoS, hSw1Other⟩ :=
    nestedSacTransfer_grant_ok (ctx := e4.ctx) wCtrl wSwap 2000
      (by rw [hCtx]; exact wCtx_permissive wCtrl wTokA) hSwWfA0
      (by rw [hSwapFrames]; rfl) hSwapFrames (by decide) (by decide) (wTransferGrant wTokA wCtrl wSwap 2000) rfl
      hSwapTrackers (by intro t ht; simp only [List.mem_singleton] at ht; subst ht; simp [InvokerAuth.Tracker.push, hUsedGrantor]; decide)
      rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSw1Exp : InvokerAuth.expire sw1.auth.invokerTrackers = sw1.auth.invokerTrackers := by
    rw [hSw1Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.push, Auth.Tracker.push]
  obtain ⟨sw2, hSw2, hSw2WfA, hSw2Auth, hSw2Ttl, hSw2NoS, hSw2Other⟩ :=
    nestedSacTransfer_direct_ok (ctx := e4.ctx) wSwap wFeeR 10
      (by rw [hCtx]; exact wCtx_permissive wCtrl wTokA) hSw1WfA
      (by rw [hSw1Auth, hSwapFrames]; rfl) (by rw [hSw1Auth, hSwapFrames])
      (by decide) rfl hSw1Exp (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSwSet := nestedStorageSet_ok e4.ctx sw2 wSwap swapFeeCodec wTokA (0 + 10) (by rw [hCtx]; exact fun _ => rfl)
  set sw3Store := SorobanLean.Host.Storage.updateSlot sw2.store
    ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩
    (some ⟨swapFeeCodec.encodeValue (0 + 10), match sw2.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ with
      | some previous => previous.liveUntilLedger | none => (withContractCtx e4.ctx wSwap).storage.ttlForNewEntry .persistent⟩)
  let sw3 : LedgerState.State := { sw2 with store := sw3Store }
  have hSw3NoRef : ∀ cid ref, sw3.store ⟨cid, .persistent, .executableTag ref⟩ = none := by
    intro cid ref
    have hNe : (⟨cid, .persistent, .executableTag ref⟩ :
        SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ := by
      intro h; injection h with _ _ hK; simp [swapFeeCodec] at hK
    simp [sw3, sw3Store, SorobanLean.Host.Storage.updateSlot, hNe, hSw2WfA.noRef cid ref]
  have hSw3WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw3 (updateBal wInitBal wUser wCtrl 1000) :=
    (hWfB.withAuth sw2.auth).of_other_contract_store hSw2NoS (by rw [hSw2Ttl, hSw1Ttl]; rfl) hSw3NoRef fun slot hS => by
      have hNe : slot ≠ ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokA⟩ :=
        fun h => (by decide : wTokB ≠ wSwap) (by rw [← hS, h])
      simp only [sw3, sw3Store, SorobanLean.Host.Storage.updateSlot, hNe, ↓reduceIte]
      rw [hSw2Other slot (by rw [hS]; decide), hSw1Other slot (by rw [hS]; decide)]; rfl
  obtain ⟨sw4, hSw4, hSw4WfB, hSw4Auth, _, hSw4NoS, _⟩ :=
    nestedSacTransfer_direct_ok (ctx := e4.ctx) wSwap wCtrl 2000
      (by rw [hCtx]; exact wCtx_permissive wCtrl wTokB) hSw3WfB
      (by change LedgerState.reentryDistance sw2.auth.frames wTokB = none; rw [hSw2Auth, hSw1Auth, hSwapFrames]; rfl)
      (by change sw2.auth.frames = _; rw [hSw2Auth, hSw1Auth, hSwapFrames])
      (by decide) rfl
      (by change InvokerAuth.expire sw2.auth.invokerTrackers = sw2.auth.invokerTrackers; rw [hSw2Auth]; exact hSw1Exp)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let sw5 : LedgerState.State := { sw4 with events := Events.record sw4.events wSwap [.symbol "swap".toUTF8] (StellarAsset.intValue 2000) }
  have hFeeVal : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
  have hSwapBody : (mockSwapAggregatorBody wAddrs e4.ctx swapReq).run swapEntered = (.ok (StellarAsset.intValue 2000), sw5) := by
    unfold mockSwapAggregatorBody
    have hNotSlip : ¬ ((2000 : Int) < 1900) := by decide
    simp only [swapReq, wAddrs, hFeeVal, hNotSlip, ↓reduceIte, Bind.bind, ExceptT.bind, ExceptT.bindCont,
      ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
    rw [show nestedSacTransfer e4.ctx wTokA (.contract wCtrl) (.contract wSwap) 2000 swapEntered = (.ok (), sw1) from hSw1]
    dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show nestedSacTransfer e4.ctx wTokA (.contract wSwap) (.contract wFeeR) 10 sw1 = (.ok (), sw2) from hSw2]
    dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show nestedStorageSet e4.ctx wSwap swapFeeCodec wTokA (0 + 10) sw2 = (.ok (), sw3) from hSwSet]
    dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure]
    rw [show nestedSacTransfer e4.ctx wTokB (.contract wSwap) (.contract wCtrl) 2000 sw3 = (.ok (), sw4) from hSw4]
    dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont, nestedEmitEvent, StateT.pure, Pure.pure]
  have hSwapCall := ledgerCall_ok (by simp only [LedgerState.State.activeFrames, hNoS, hFrames]; rfl) hSwapBody
  let usedCtrlSwap : InvokerAuth.Tracker :=
    ⟨wCtrl, { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [[]], frames := [⟨swapInv, none⟩] }⟩
  have hSwapPopAuth : (LedgerState.popAuthFrame sw5).auth = { e4.state.auth with invokerTrackers := [usedUser] } := by
    change sw5.auth.popFrame = _
    have hSw5A : sw5.auth = { swapEntered.auth with invokerTrackers := InvokerAuth.expire ([usedUser.push swapInv] ++ [usedCtrlSwap]) } := by
      change sw4.auth = _; rw [hSw4Auth]; change sw2.auth = _; rw [hSw2Auth, hSw1Auth]
    rw [hSw5A]
    cases hA : e4.state.auth with
    | mk s fr tr itr =>
      rw [hA] at hTrackers; dsimp only at hTrackers; subst hTrackers
      let ctrlSw : InvokerAuth.Tracker := ⟨wCtrl, { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [[]], frames := [⟨swapInv, none⟩] }⟩
      have hCtrlPend : ctrlSw.pending = false := rfl
      have hPopU : (usedUser.push swapInv).pop = usedUser := hUsedPopPush swapInv
      have hCtrlPop : ctrlSw.pop.pending = true := by simp [ctrlSw, InvokerAuth.Tracker.pop, Auth.Tracker.pop, InvokerAuth.Tracker.pending]
      simp only [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
        SourceAccountAuth.State.popFrame, List.map_map, Function.comp_def, List.drop_succ_cons, List.drop_zero,
        InvokerAuth.popTrackers, InvokerAuth.expire, Auth.Tracker.pop_push, List.map_id', hA, usedCtrlSwap,
        List.cons_append, List.nil_append, List.reverse_cons, List.reverse_nil, List.dropWhile,
        show ({ grantor := wCtrl, invocation := { root := wTransferGrant wTokA wCtrl wSwap 2000, consumed := [[]], frames := [⟨swapInv, none⟩] } } : InvokerAuth.Tracker) = ctrlSw from rfl,
        hCtrlPend]
      rw [List.map_cons, List.map_cons, List.map_nil, hPopU]
      simp [List.dropWhile, hCtrlPop, hUsedPend]
  have hSwapPopNoS : (LedgerState.popAuthFrame sw5).signedAuthorization = none := by simp [LedgerState.popAuthFrame, sw5, hSw4NoS]
  let e5 : EnvState := { e4 with state := LedgerState.popAuthFrame sw5 }
  refine ⟨e5, ?_, hCtx, by simpa [e5, LedgerState.popAuthFrame, sw5, hSw4NoS] using (hSw4WfB.withEvents _).withAuth _,
    hSwapPopAuth, hSwapPopNoS⟩
  unfold mockSwapAggregatorExecute HostBridge.invokeContract HostBridge.liftHost
  have hCond : decide (0 < swapReq.amountIn ∧ 0 < swapReq.minOut ∧ swapReq.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ swapReq.amountOut) = true := by
    unfold swapReq SWAP_FEE_CAP; decide
  rw [hCond, requireCond_true, bind_ok]
  have hSwapCall' : LedgerState.call .prohibited wAddrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue swapReq.amountIn, StellarAsset.intValue swapReq.minOut]
      (mockSwapAggregatorBody wAddrs e4.ctx swapReq) e4.state =
      (.ok (StellarAsset.intValue 2000), LedgerState.popAuthFrame sw5) := hSwapCall
  rw [hSwapCall']; simp only [Except.map, bind_ok]; dsimp only [swapReq, e5]; rw [hFeeVal]

/-- Concrete non-vacuity witness 2: full `multiplyFlow` strategy with `MockSwapAggregator`
over TWO distinct SAC tokens (`wTokA` debt, `wTokB` collateral) concretely succeeds. -/
theorem strategy_multiply_with_swap_nonvacuous :
    let env := wEnv wCtrl wUser "multiply" [wTransferGrant wTokB wUser wCtrl 1000]
    let req : MultiplyRequest :=
      { accountId := 1, hubId := 1, debtTokenId := wTokA, colTokenId := wTokB,
        initialCol := 1000, debtAmount := 2000, strategyFee := 0,
        minColOut := 1900, swappedColOut := 2000, swapFeeBps := 50,
        prevSwapFeeAccrued := 0, debtMarket := wMarket, colMarket := wMarket,
        account := wAccount }
    ∃ aOut swapFee totalCol next,
      multiplyFlow wAddrs (.contract wUser) env req = ok ((aOut, swapFee, totalCol), next) ∧
      aOut.isHealthyLtv = true ∧
      swapFee = 10 ∧ totalCol = 3000 ∧
      sumBalances wTokA next.state.store wAddrs.fiveParties =
        sumBalances wTokA env.state.store wAddrs.fiveParties ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties =
        sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokA next.state.store wCtrl = 0 ∧
      sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have hWfA0 := wStore_wellFormed wTokA (Or.inl rfl) env.state rfl rfl rfl
  have hWfB0 := wStore_wellFormed wTokB (Or.inr rfl) env.state rfl rfl rfl
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  let usedUser : InvokerAuth.Tracker :=
    ⟨wUser, { root := wTransferGrant wTokB wUser wCtrl 1000, consumed := [[]], frames := [⟨⟨wCtrl, "multiply", []⟩, none⟩] }⟩
  obtain ⟨e2, h2, h2Ctx, h2WfB, h2Auth0, h2Ttl, h2NoS, h2Other⟩ :=
    sacTransferOn_grant_ok wUser wCtrl 1000 (wCtx_permissive wCtrl wTokB) hWfB0
      rfl rfl (by decide) (by decide) (wTransferGrant wTokB wUser wCtrl 1000) rfl rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have h2Auth : e2.state.auth = { env.state.auth with invokerTrackers := [usedUser] } := by
    simpa [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.start, usedUser] using h2Auth0
  have h2WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 e2.state wInitBal :=
    hWfA0.of_other_contract_store h2NoS h2Ttl h2WfB.noRef fun slot hS => h2Other slot (by rw [hS]; decide)
  let nextDebtMarket : PoolMarketState :=
    { wMarket with cash := wMarket.cash - 2000, totalBorrowed := wMarket.totalBorrowed + 2000, revenue := wMarket.revenue + 0 }
  obtain ⟨e3, h3, h3Ctx, h3WfA, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    invokeTransferWriteEmit_direct_ok e2 wPool "create_strategy" [StellarAsset.intValue 2000]
      wCtrl 2000 poolMarketCodec ⟨1, wTokA⟩ nextDebtMarket "pool_strategy_borrow" (StellarAsset.intValue 2000)
      (by rw [h2Ctx]; exact wCtx_permissive wCtrl wTokA) h2WfA (by rw [h2Auth]; rfl) (by rw [h2Auth]; rfl) (by decide)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker])
      (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by rw [h2Auth]; simp [InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  have h3WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 e3.state (updateBal wInitBal wUser wCtrl 1000) :=
    h2WfB.of_other_contract_store h3NoS (by rw [h3Ttl]) h3WfA.noRef fun slot hS => h3Other slot (by rw [hS]; decide) (by rw [hS]; decide)
  let e4 : EnvState := { e3 with state := { e3.state with
    auth := { e3.state.auth with invokerTrackers := [usedUser, InvokerAuth.Tracker.start wCtrl (wTransferGrant wTokA wCtrl wSwap 2000)] } } }
  have h4 : addInvokerTransferGrant e3 wTokA (.contract wCtrl) (.contract wSwap) 2000 = ok e4 := by
    unfold addInvokerTransferGrant
    have hFr : e3.state.auth.frames = ⟨wCtrl, "multiply", []⟩ :: [⟨wUser, "caller", []⟩] := by rw [h3Auth, h2Auth]; rfl
    have hTr : e3.state.auth.invokerTrackers = [usedUser] := by rw [h3Auth, h2Auth]
    simp [SourceAccountAuth.addInvokerGrants_appends _ _ _ _ hFr, hTr, e4, wTransferGrant, StellarAsset.Address.value]
  obtain ⟨e5, h5, h5Ctx, h5WfB, h5Auth, h5NoS⟩ :=
    wMockSwap_multiply_ok e4 usedUser (by change e3.ctx = _; rw [h3Ctx, h2Ctx]; rfl) h3NoS
      (by change e3.state.auth.frames = _; rw [h3Auth, h2Auth]; rfl) rfl rfl rfl
      (fun f => by simp [InvokerAuth.Tracker.pop, InvokerAuth.Tracker.push, Auth.Tracker.pop, Auth.Tracker.push, usedUser])
      (h3WfA.withAuth _) (h3WfB.withAuth _)
  obtain ⟨e6, h6, h6Ctx, _, h6Auth, _, h6NoS, _⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 3000 (by rw [h5Ctx]; exact wCtx_permissive wCtrl wTokB) h5WfB
      (by rw [h5Auth]; dsimp only [e4]; rw [h3Auth, h2Auth]; rfl)
      (by rw [h5Auth]; dsimp only [e4]; rw [h3Auth, h2Auth]; rfl)
      (by decide) rfl (by rw [h5Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let nextColMarket : PoolMarketState := { wMarket with cash := wMarket.cash + 3000, totalSupplied := wMarket.totalSupplied + 3000 }
  obtain ⟨e7, h7, h7Ctx, _, _, _, _, _⟩ :=
    invokeWriteEmit_ok e6 wPool "supply" [StellarAsset.intValue 3000]
      poolMarketCodec ⟨1, wTokB⟩ nextColMarket "pool_supply" (StellarAsset.intValue 3000)
      (by rw [h6Ctx, h5Ctx]; exact fun _ => rfl) h6NoS
      (by rw [h6Auth, h5Auth]; dsimp only [e4]; rw [h3Auth, h2Auth]; rfl)
      (by rw [h6Auth, h5Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser]) (fun _ => by simp [poolMarketCodec])
  let nextAccount : AccountPositionState := { wAccount with collateral := wAccount.collateral + 3000, debt := wAccount.debt + 2000 }
  have hHealthy : nextAccount.isHealthyLtv = true := by
    unfold AccountPositionState.isHealthyLtv AccountPositionState.totalCollateralVal AccountPositionState.totalDebtVal BPS nextAccount wAccount; decide
  obtain ⟨e8, h8, _, _, _, _, _⟩ :=
    storageSetOn_ok e7 wCtrl controllerAccountCodec 1 nextAccount (by rw [h7Ctx, h6Ctx, h5Ctx]; exact fun _ => rfl)
  obtain ⟨e9, h9, _, _, _⟩ := emitEventOn_spec e8 wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue 3000)
  have hFlow : multiplyFlow wAddrs (.contract wUser) env req = ok ((nextAccount, 10, 3000), e9) := by
    unfold multiplyFlow swapLeg supplyToPoolCommitLeg
    have hC1 : decide (wTokA ≠ wTokB ∧ (0 : Int) ≤ 1000 ∧ (0 : Int) < 2000 ∧ (0 : Int) ≤ 0 ∧ (0 : Int) < 2000) = true := by
      unfold wTokA wTokB; decide
    have hC2 : decide ((2000 : Int) - 0 ≤ wMarket.cash) = true := by unfold wMarket; decide
    simp only [wAddrs, req, hAuth, hC1, hC2, requireCond_true, h2, bind_ok]
    rw [show invokeTransferWriteEmit e2 wPool "create_strategy" [StellarAsset.intValue 2000]
        wTokA (.contract wPool) (.contract wCtrl) (2000 - 0) poolMarketCodec ⟨1, wTokA⟩
        { wMarket with cash := wMarket.cash - (2000 - 0), totalBorrowed := wMarket.totalBorrowed + 2000, revenue := wMarket.revenue + 0 }
        "pool_strategy_borrow" (StellarAsset.intValue (2000 - 0)) = ok e3 from h3, bind_ok,
      show addInvokerTransferGrant e3 wTokA (.contract wCtrl) (.contract wSwap) (2000 - 0) = ok e4 from h4, bind_ok,
      show mockSwapAggregatorExecute
        { userId := wUser, poolId := wPool, controllerId := wCtrl, swapAggregatorId := wSwap,
          feeRecipientId := wFeeR, defindexId := wDefx } e4
        { trader := wCtrl, recipient := wCtrl, tokenIn := wTokA, tokenOut := wTokB,
          amountIn := 2000 - 0, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0 } = ok ((10, 2000), e5) from h5, bind_ok,
      show sacTransferOn e5 wTokB (.contract wCtrl) (.contract wPool) (1000 + 2000) = ok e6 from h6, bind_ok,
      show invokeWriteEmit e6 wPool "supply" [StellarAsset.intValue (1000 + 2000)] poolMarketCodec ⟨1, wTokB⟩
        { wMarket with cash := wMarket.cash + (1000 + 2000), totalSupplied := wMarket.totalSupplied + (1000 + 2000) }
        "pool_supply" (StellarAsset.intValue (1000 + 2000)) = ok e7 from h7, bind_ok,
      show ({ wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 } :
        AccountPositionState).isHealthyLtv = true from hHealthy, requireCond_true, bind_ok,
      show storageSetOn e7 wCtrl controllerAccountCodec 1
        { wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 } = ok e8 from h8, bind_ok,
      show emitEventOn e8 wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue (1000 + 2000)) = ok e9 from h9, bind_ok]
    rfl
  have hSpec := multiplyFlow_conservation_no_stranded_and_isolation wAddrs env e9 req nextAccount 10 3000
    wAddrs_distinct wTokA_disjoint wTokB_disjoint hFlow
  have hCtrlA0 : sacBalOf wTokA env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using wStore_sacBal_tok wTokA (Or.inl rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hCtrlB0 : sacBalOf wTokB env.state.store wCtrl = 0 := by
    simpa [env, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  refine ⟨nextAccount, 10, 3000, e9, hFlow, hHealthy, rfl, rfl, hSpec.2.2.2.2.2.1, hSpec.2.2.2.2.2.2.1, ?_, ?_⟩
  · rw [show wCtrl = wAddrs.controllerId from rfl, hSpec.2.2.2.2.2.2.2.1]; exact hCtrlA0
  · rw [show wCtrl = wAddrs.controllerId from rfl, hSpec.2.2.2.2.2.2.2.2.1]; exact hCtrlB0

/-- Concrete non-vacuity witness 3: `defindexDepositFlow` and `defindexHarvestFlow` both
concretely succeed on `EnvState`, with 6-party SAC balance conservation, zero stranded tokens
in `defindexId`, and exact 12-decimal floor PPS (`1.05 * 10^12`). -/
theorem defindex_deposit_and_harvest_nonvacuous :
    let env := wEnv wCtrl wUser "deposit" [wTransferGrant wTokB wUser wDefx 1000]
    let req : DeFindexDepositRequest :=
      { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000,
        market := wMarket, account := wAccount }
    (∃ mOut aOut next,
      defindexDepositFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧
      sumBalances wTokB next.state.store wAddrs.allParties =
        sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wDefx = 0 ∧
      sacBalOf wTokB next.state.store wPool = 51000) ∧
    (∃ pps nextH,
      defindexHarvestFlow wAddrs (.contract wUser) env (105 * 10^25) = ok (pps, nextH) ∧
      pps = 105 * 10^10) := by
  intro env req
  have hWf0 := wStore_wellFormed wTokB (Or.inr rfl) env.state rfl rfl rfl
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  constructor
  · let usedUser : InvokerAuth.Tracker :=
      ⟨wUser, { root := wTransferGrant wTokB wUser wDefx 1000, consumed := [[]], frames := [⟨⟨wCtrl, "deposit", []⟩, none⟩] }⟩
    obtain ⟨e2, h2, h2Ctx, h2Wf, h2Auth0, _, _, _⟩ :=
      sacTransferOn_grant_ok wUser wDefx 1000 (wCtx_permissive wCtrl wTokB) hWf0
        rfl rfl (by decide) (by decide) (wTransferGrant wTokB wUser wDefx 1000) rfl rfl rfl
        (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
    have h2Auth : e2.state.auth = { env.state.auth with invokerTrackers := [usedUser] } := by
      simpa [InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.start, usedUser] using h2Auth0
    obtain ⟨e3, h3, h3Ctx, _, h3Auth, _, h3NoS, _⟩ :=
      invokeTransferWriteEmit_direct_ok e2 wDefx "forward_deposit" [StellarAsset.intValue 1000]
        wPool 1000 vaultAccountCodec (.contract wUser) 1 "defindex_deposit" (StellarAsset.intValue 1000)
        (by rw [h2Ctx]; exact wCtx_permissive wCtrl wTokB) h2Wf (by rw [h2Auth]; rfl) (by rw [h2Auth]; rfl) (by decide)
        (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker])
        (by rw [h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
        (by rw [h2Auth]; simp [InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser])
        (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [vaultAccountCodec])
    let nextMarket : PoolMarketState := { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
    obtain ⟨e4, h4, h4Ctx, _, _, _, _, _⟩ :=
      invokeWriteEmit_ok e3 wPool "supply" [StellarAsset.intValue 1000]
        poolMarketCodec ⟨1, wTokB⟩ nextMarket "pool_supply" (StellarAsset.intValue 1000)
        (by rw [h3Ctx, h2Ctx]; exact fun _ => rfl) h3NoS (by rw [h3Auth, h2Auth]; rfl)
        (by rw [h3Auth, h2Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending, usedUser]) (fun _ => by simp [poolMarketCodec])
    let nextAccount : AccountPositionState := { wAccount with collateral := wAccount.collateral + 1000 }
    obtain ⟨e5, h5, _, _, _, _, _⟩ :=
      storageSetOn_ok e4 wCtrl controllerAccountCodec 1 nextAccount (by rw [h4Ctx, h3Ctx, h2Ctx]; exact fun _ => rfl)
    have hFlow : defindexDepositFlow wAddrs (.contract wUser) env req = ok ((nextMarket, nextAccount), e5) := by
      unfold defindexDepositFlow
      have hPos : decide ((0 : Int) < 1000) = true := by decide
      simp only [req, wAddrs, hAuth, hPos, requireCond_true, h2, h3, bind_ok]
      rw [show invokeWriteEmit e3 wPool "supply" [StellarAsset.intValue 1000] poolMarketCodec ⟨1, wTokB⟩
          { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
          "pool_supply" (StellarAsset.intValue 1000) = ok e4 from h4, bind_ok,
        show storageSetOn e4 wCtrl controllerAccountCodec 1
          { wAccount with collateral := wAccount.collateral + 1000 } = ok e5 from h5, bind_ok]
    have hSpec := defindexDepositFlow_conservation_and_isolation wAddrs env e5 req nextMarket nextAccount wAddrs_distinct wTokB_disjoint hFlow
    have hDefx0 : sacBalOf wTokB env.state.store wDefx = 0 := by
      simpa [env, wEnv, wInitBal, wUser, wPool, wSwap, wDefx] using wStore_sacBal_tok wTokB (Or.inr rfl) wDefx (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr rfl)))))
    have hPool0 : sacBalOf wTokB env.state.store wPool = 50000 := by
      simpa [env, wEnv, wInitBal, wUser, wPool] using wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))
    refine ⟨nextMarket, nextAccount, e5, hFlow, hSpec.2.2.2.1, ?_, ?_⟩
    · rw [show wDefx = wAddrs.defindexId from rfl, hSpec.2.2.2.2.1]; exact hDefx0
    · have hP := hSpec.2.2.2.2.2.1; simp only [wAddrs, req] at hP; omega
  · obtain ⟨eH, hH, _, _, _⟩ := emitEventOn_spec env wDefx [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
      (.vector [(StellarAsset.Address.contract wUser).value, StellarAsset.intValue 0, StellarAsset.intValue ((105 * 10^25 : Int) / PPS_SCALE)])
    refine ⟨(105 * 10^25 : Int) / PPS_SCALE, eH, ?_, by unfold PPS_SCALE; decide⟩
    unfold defindexHarvestFlow
    have hNonneg : decide ((0 : Int) ≤ 105 * 10^25) = true := by decide
    simp only [wAddrs, hAuth, hNonneg, requireCond_true, hH, bind_ok]

/-- Store matching `wStore` on all persistent/instance slots with `allowance(wSwap, wPool) = 0` on `wTokB`. -/
private def wFlashStore : LedgerState.Store :=
  SorobanLean.Host.Storage.updateSlot wStore
    ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
    (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)

/-- Concrete non-vacuity witness 4: full pull-based `poolFlashLoanFlow` concretely succeeds from
zero pre-loan allowance (`100` amount, `9` bps, `1`-stroop fee floor, `approve` callback, `transferFrom` pull). -/
theorem pool_flash_loan_pull_nonvacuous :
    let baseEnv := wEnv wCtrl wUser "flash_loan" []
    let env : EnvState := { baseEnv with state := { baseEnv.state with store := wFlashStore } }
    let req : PoolFlashLoanRequest :=
      { hubId := 1, tokenId := wTokB, receiverId := wSwap, amount := 100,
        callback := .approveRepayment 101 1000,
        market := { wMarket with flashloanFeeBps := 9 } }
    SacAllowance.read (wCtx wTokB).storage wTime env.state.store
      (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 ∧
    flashFeeHalfUp 100 9 = 0 ∧
    flashFee 100 9 = 1 ∧
    ∃ mOut next,
      poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((mOut, 1), next) ∧
      mOut.cash = 50001 ∧ mOut.revenue = 1 ∧
      sumBalances wTokB next.state.store wAddrs.allParties =
        sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wPool = 50001 ∧
      sacBalOf wTokB next.state.store wSwap = 49999 := by
  intro baseEnv env req
  have hFeeHalf : flashFeeHalfUp 100 9 = 0 := by unfold flashFeeHalfUp BPS; decide
  have hFeeOne : flashFee 100 9 = 1 := by unfold flashFee; rw [hFeeHalf]; decide
  have hInitSlot : wFlashStore ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by simp [wFlashStore]
  have hInitReadEntry : SacAllowance.readEntry (wCtx wTokB).storage wFlashStore
      (.contractAddress wSwap) (.contractAddress wPool) = .ok (some ⟨0, 1000⟩) :=
    sacAllowance_readEntry_at (sctx := (wCtx wTokB).storage) (tok := wTokB) rfl
      (fun _ => rfl) (by unfold SacContractBalance.Fits; decide) hInitSlot
  have hInitAllowZero : SacAllowance.read (wCtx wTokB).storage wTime env.state.store
      (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 := by
    simpa [env, baseEnv] using SacAllowance.read_live (wCtx wTokB).storage wTime wFlashStore
      (.contractAddress wSwap) (.contractAddress wPool) ⟨0, 1000⟩ hInitReadEntry (by unfold wTime; decide)
  refine ⟨hInitAllowZero, hFeeHalf, hFeeOne, ?_⟩
  have hWfBase := wStore_wellFormed wTokB (Or.inr rfl) baseEnv.state rfl rfl rfl
  have hFlashNonTemp : ∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → wFlashStore slot = wStore slot := fun slot hNT => by
    have hNe : slot ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ :=
      fun hEq => hNT (hEq ▸ rfl)
    simp [wFlashStore, SorobanLean.Host.Storage.updateSlot, hNe]
  have hWfEnv : WellFormedSacToken wTokB wAddrs.allParties 600000 env.state wInitBal :=
    hWfBase.of_nonTemp_store rfl rfl hFlashNonTemp
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  let poolInv : Auth.Invocation RuntimeVal := ⟨wPool, "flash_loan", [StellarAsset.intValue 100]⟩
  let st0 := LedgerState.pushAuthFrame poolInv env.state
  have hSt0Frames : st0.auth.frames = poolInv :: ⟨wCtrl, "flash_loan", []⟩ :: [⟨wUser, "caller", []⟩] := rfl
  have hSt0Trackers : InvokerAuth.expire st0.auth.invokerTrackers = st0.auth.invokerTrackers := rfl
  have hSt0Wf : WellFormedSacToken wTokB wAddrs.allParties 600000 st0 wInitBal := hWfEnv.withAuth _
  obtain ⟨st1, hPay, hWf1, hSt1Auth, _, hSt1NoS, _⟩ :=
    nestedSacTransfer_direct_ok (ctx := env.ctx) wPool wSwap 100 (wCtx_permissive wCtrl wTokB)
      hSt0Wf (by rw [hSt0Frames]; rfl) hSt0Frames (by decide) rfl hSt0Trackers
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hPreBal : sacBalOf wTokB st0.store wPool = 50000 := by
    have hEq := sacBalOf_eq_of_slot_eq (hFlashNonTemp ⟨wTokB, .persistent, SacContractBalance.key wPool⟩ (by simp))
    change sacBalOf wTokB wFlashStore wPool = 50000
    rw [hEq, wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))]; unfold wInitBal wUser wPool; decide
  have hPayBal : sacBalOf wTokB st1.store wPool = 49900 := by
    have hEff := (nestedSacTransfer_balance_effect hPay).2.2 (by decide)
    rw [hEff.1, hPreBal]; decide
  have hSt1AllowSlot : st1.store ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    obtain ⟨_, hTr, _, hPopSt, _⟩ := nestedSacTransfer_elim hPay
    rw [hPopSt]
    exact (StellarAsset.transfer_preserves_other_slots rfl hTr _ (fun _ hEq => by cases hEq)).trans hInitSlot
  let cbInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_flash_loan", [StellarAsset.intValue 100, StellarAsset.intValue 1]⟩
  let cbEntered := LedgerState.pushAuthFrame cbInv st1
  have hCbFrames : cbEntered.auth.frames = cbInv :: poolInv :: ⟨wCtrl, "flash_loan", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hSt1Auth, hSt0Frames]
  have hCbTrackers : InvokerAuth.expire cbEntered.auth.invokerTrackers = cbEntered.auth.invokerTrackers := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hSt1Auth, st0, env, baseEnv, wEnv, wAuthWithGrants, InvokerAuth.pushTrackers, InvokerAuth.expire]
  have hCbWf1 : WellFormedSacToken wTokB wAddrs.allParties 600000 cbEntered (updateBal wInitBal wPool wSwap 100) := by
    simpa [cbEntered, LedgerState.pushAuthFrame, hSt1NoS] using hWf1.withAuth (st1.auth.pushFrame cbInv)
  obtain ⟨stAfterApp, hNestedApp, hAppStore, hWfApp, hAppAuth, _, hAppNoS⟩ :=
    nestedSacApprove_direct_ok (ctx := env.ctx) wSwap wPool 0 101 1000
      (wCtx_permissive wCtrl wTokB) hCbWf1 (by rw [hCbFrames]; rfl) hCbFrames (by decide) rfl hCbTrackers
      (by decide) (by unfold SacContractBalance.Fits; decide) (by unfold SacContractBalance.Fits; decide)
      (by unfold env baseEnv wEnv wCtx wTime; decide) (by unfold env baseEnv wEnv wCtx wTime; decide) hSt1AllowSlot
  have hCbCall := ledgerCall_ok (st := st1) (callee := wSwap) (func := "execute_flash_loan")
    (args := [StellarAsset.intValue 100, StellarAsset.intValue 1])
    (by simp [LedgerState.State.activeFrames, hSt1NoS, hSt1Auth, hSt0Frames]; rfl)
    (by
      show (flashCallbackBody wAddrs env.ctx req).run cbEntered = (.ok .void, stAfterApp)
      unfold flashCallbackBody
      simp only [req, wAddrs, Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
      rw [show nestedSacApprove env.ctx wTokB (.contract wSwap) (.contract wPool) 101 1000 cbEntered = (.ok (), stAfterApp) from hNestedApp]; rfl)
  set stAfterCb := LedgerState.popAuthFrame stAfterApp
  have hStAfterCbAuth : stAfterCb.auth = st0.auth := by
    change stAfterApp.auth.popFrame = st0.auth; rw [hAppAuth]; change (st1.auth.pushFrame cbInv).popFrame = st0.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants, afterFailedChild_eq_self st1.auth (by rw [hSt1Auth]; exact hSt0Trackers), hSt1Auth]
  have hStAfterCbNoS : stAfterCb.signedAuthorization = none := by simp [stAfterCb, LedgerState.popAuthFrame, hAppNoS]
  have hWfAfterCb : WellFormedSacToken wTokB wAddrs.allParties 600000 stAfterCb (updateBal wInitBal wPool wSwap 100) :=
    ⟨hStAfterCbNoS, hWfApp.ttlLive, hWfApp.noRef, hWfApp.noRefTtl, hWfApp.hasAsset, hWfApp.hasMeta, hWfApp.hasBal⟩
  have hCbBal : sacBalOf wTokB stAfterCb.store wPool = 49900 := by
    have hSlotNe : (⟨wTokB, .persistent, SacContractBalance.key wPool⟩ : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ := fun h => by cases h
    change sacBalOf wTokB stAfterApp.store wPool = 49900
    rw [hAppStore, sacBalOf_eq_of_slot_eq (s₂ := cbEntered.store) (by simp [SorobanLean.Host.Storage.updateSlot, hSlotNe])]
    exact hPayBal
  have hAllowSlot101 : stAfterCb.store ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨101, 1000⟩, some 1000⟩ := by
    change stAfterApp.store _ = _; rw [hAppStore]; simp [SorobanLean.Host.Storage.updateSlot]
  obtain ⟨stAfterAllow, hNestedAllow, hAllowStore, hWfAllow, hAllowAuth, _, _⟩ :=
    nestedSacAllowance_ok (ctx := env.ctx) wSwap wPool (v := ⟨101, 1000⟩) (entryTtl := some 1000)
      (wCtx_permissive wCtrl wTokB) hWfAfterCb (by rw [hStAfterCbAuth, hSt0Frames]; rfl)
      (by rw [hStAfterCbAuth]; exact hSt0Trackers) (by unfold SacContractBalance.Fits; decide)
      (by unfold env baseEnv wEnv wCtx wTime; decide) hAllowSlot101
  obtain ⟨stAfterPull, hNestedPull, _, _, _, _, _⟩ :=
    nestedSacTransferFrom_direct_ok (ctx := env.ctx) wPool wSwap wPool 101 101 1000
      (wCtx_permissive wCtrl wTokB) hWfAllow (by rw [hAllowAuth, hStAfterCbAuth, hSt0Frames]; rfl)
      (by rw [hAllowAuth, hStAfterCbAuth, hSt0Frames]) (by decide) rfl (by rw [hAllowAuth, hStAfterCbAuth]; exact hSt0Trackers)
      (by w_party) (by w_party) (by decide) (by decide) (by decide) (by w_fits)
      (by unfold SacContractBalance.Fits; decide) (by unfold SacContractBalance.Fits; decide)
      (by w_fits) (by w_fits) (by unfold env baseEnv wEnv wCtx wTime; decide)
      (by unfold env baseEnv wEnv wCtx wTime; decide) (by rw [hAllowStore]; exact hAllowSlot101)
  have hPullBal : sacBalOf wTokB stAfterPull.store wPool = 50001 := by
    have hEff := (nestedSacTransferFrom_balance_effect hNestedPull).2.2 (by decide)
    rw [hEff.2.1, hAllowStore, hCbBal]; decide
  let nextMkt : PoolMarketState :=
    { { wMarket with flashloanFeeBps := 9 } with
      cash := ({ wMarket with flashloanFeeBps := 9 } : PoolMarketState).cash + 1
      revenue := ({ wMarket with flashloanFeeBps := 9 } : PoolMarketState).revenue + 1 }
  have hSet := nestedStorageSet_ok env.ctx stAfterPull wPool poolMarketCodec ⟨1, wTokB⟩ nextMkt (fun _ => rfl)
  set stSetStore := SorobanLean.Host.Storage.updateSlot stAfterPull.store
    ⟨wPool, .persistent, poolMarketCodec.encodeKey ⟨1, wTokB⟩⟩
    (some ⟨poolMarketCodec.encodeValue nextMkt, match stAfterPull.store ⟨wPool, .persistent, poolMarketCodec.encodeKey ⟨1, wTokB⟩⟩ with
      | some previous => previous.liveUntilLedger | none => (withContractCtx env.ctx wPool).storage.ttlForNewEntry .persistent⟩)
  let stSet : LedgerState.State := { stAfterPull with store := stSetStore }
  let stFin : LedgerState.State := { stSet with events := Events.publish stSet.events wPool [.symbol "flash_loan".toUTF8] (StellarAsset.intValue 1) }
  have hBody : (poolFlashLoanBody wAddrs env.ctx req).run st0 = (.ok (StellarAsset.intValue 1), stFin) := by
    unfold poolFlashLoanBody
    simp only [requireHostCond, Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
    rw [show nestedSacTransfer env.ctx req.tokenId (.contract wAddrs.poolId) (.contract req.receiverId) req.amount st0 = (.ok (), st1) from by simpa [req, wAddrs, ExceptT.run] using hPay]
    have hChk1 : decide (sacBalOf req.tokenId st1.store wAddrs.poolId = sacBalOf req.tokenId st0.store wAddrs.poolId - req.amount) = true := by simp only [req, wAddrs, hPayBal, hPreBal]; decide
    dsimp only [getHostState, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [hChk1]; simp only [↓reduceIte, StateT.pure, Pure.pure, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show LedgerState.call .prohibited req.receiverId "execute_flash_loan"
        [StellarAsset.intValue req.amount, StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]
        (flashCallbackBody wAddrs env.ctx req) st1 = (.ok .void, stAfterCb) from by simpa [req, wAddrs, hFeeOne] using hCbCall]
    have hChk2 : decide (sacBalOf req.tokenId stAfterCb.store wAddrs.poolId = sacBalOf req.tokenId st0.store wAddrs.poolId - req.amount) = true := by simp only [req, wAddrs, hCbBal, hPreBal]; decide
    dsimp only [getHostState, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [hChk2]; simp only [↓reduceIte, StateT.pure, Pure.pure, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show nestedSacAllowance env.ctx req.tokenId (.contract req.receiverId) (.contract wAddrs.poolId) stAfterCb = (.ok 101, stAfterAllow) from by simpa [req, wAddrs, ExceptT.run] using hNestedAllow]
    have hAllow101 : decide (req.amount + flashFee req.amount req.market.flashloanFeeBps ≤ (101 : Int)) = true := by simp only [req, hFeeOne]; decide
    dsimp only [Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [hAllow101]; simp only [↓reduceIte, StateT.pure, Pure.pure, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show nestedSacTransferFrom env.ctx req.tokenId (.contract wAddrs.poolId) (.contract req.receiverId)
        (.contract wAddrs.poolId) (req.amount + flashFee req.amount req.market.flashloanFeeBps) stAfterAllow = (.ok (), stAfterPull) from by simpa [req, wAddrs, hFeeOne, ExceptT.run] using hNestedPull]
    have hChk3 : decide (sacBalOf req.tokenId stAfterPull.store wAddrs.poolId = sacBalOf req.tokenId st0.store wAddrs.poolId + flashFee req.amount req.market.flashloanFeeBps) = true := by simp only [req, wAddrs, hFeeOne, hPullBal, hPreBal]; decide
    dsimp only [getHostState, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [hChk3]; simp only [↓reduceIte, StateT.pure, Pure.pure, Bind.bind, StateT.bind, ExceptT.bindCont]
    rw [show nestedStorageSet env.ctx wAddrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩
        { req.market with cash := req.market.cash + flashFee req.amount req.market.flashloanFeeBps, revenue := req.market.revenue + flashFee req.amount req.market.flashloanFeeBps } stAfterPull = (.ok (), stSet) from by simp only [req, wAddrs, hFeeOne]; exact hSet]
    simp only [req, wAddrs, hFeeOne, stFin, nestedEmitEvent, Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure]
  have hPoolCall := ledgerCall_ok (by simp [LedgerState.State.activeFrames, env, baseEnv, wEnv, wAuthWithGrants]; rfl) hBody
  let nextEnv : EnvState := { env with state := LedgerState.popAuthFrame stFin }
  have hFlow : poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((nextMkt, 1), nextEnv) := by
    unfold poolFlashLoanFlow HostBridge.invokeContract HostBridge.liftHost
    have hCond : (req.market.isFlashloanable && decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
        req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId)) = true := by unfold req wAddrs wMarket wSwap wPool wCtrl; decide
    simp only [hAuth, hCond, requireCond_true, bind_ok]
    rw [show LedgerState.call .prohibited wAddrs.poolId "flash_loan" [StellarAsset.intValue req.amount]
        (poolFlashLoanBody wAddrs env.ctx req) env.state = (.ok (StellarAsset.intValue 1), LedgerState.popAuthFrame stFin) from hPoolCall]
    simp only [Except.map, bind_ok]; rw [hFeeOne]
  have hSpec := poolFlashLoanFlow_reconciliation_and_conservation wAddrs (.contract wUser) env nextEnv req
    nextMkt 1 wAddrs.allParties wTokB_disjoint wAddrs_distinct (by w_party) (by simp [ProtocolAddrs.allParties, wAddrs, req]) hFlow
  have hEnvSwap : sacBalOf wTokB env.state.store wSwap = 50000 := by
    have hEq := sacBalOf_eq_of_slot_eq (hFlashNonTemp ⟨wTokB, .persistent, SacContractBalance.key wSwap⟩ (by simp))
    change sacBalOf wTokB wFlashStore wSwap = 50000
    rw [hEq, wStore_sacBal_tok wTokB (Or.inr rfl) wSwap (Or.inr (Or.inr (Or.inr (Or.inl rfl))))]; unfold wInitBal wUser wPool wSwap; decide
  refine ⟨nextMkt, nextEnv, hFlow, by unfold nextMkt wMarket; decide, by unfold nextMkt wMarket; decide,
    hSpec.2.2.2.2.2.2.2.2.2.1, ?_, ?_⟩
  · have hP := hSpec.2.2.2.2.2.2.2.1.2; simp only [wAddrs, req] at hP; rw [hP]; change sacBalOf wTokB st0.store wPool + 1 = 50001; rw [hPreBal]; decide
  · have hS := hSpec.2.2.2.2.2.2.2.2.1; simp only [req] at hS; rw [hS, hEnvSwap]; decide

/-- Witness 5: leveraged `flashPositionFlow` executes to `ok` (`collateral = 2000, debt = 1000`, WAD healthy, 0 stranded, 6-party conserved). -/
theorem flashPositionFlow_concrete_nonvacuous :
    let env := wEnv wCtrl wUser "flash_position" []
    let req : FlashPositionRequest :=
      { accountId := 7, hubId := 1, debtTokenId := wTokB, colTokenId := wTokA, receiverId := wSwap,
        amount := 1000, minCollateral := 2000, colDelivered := 2000, colPriceWad := WAD, debtPriceWad := WAD,
        colDecimals := 7, debtDecimals := 7, debtMarket := wMarket, colMarket := wMarket, account := wAccount }
    ∃ aOut debtMktOut colMktOut next,
      flashPositionFlow wAddrs (.contract wUser) env req = ok ((aOut, debtMktOut, colMktOut, 2000, 0), next) ∧
      aOut.collateral = 2000 ∧ aOut.debt = 1000 ∧ debtMktOut.cash = 49000 ∧ debtMktOut.totalBorrowed = 1000 ∧
      debtMktOut.revenue = 0 ∧ colMktOut.cash = 52000 ∧ colMktOut.totalSupplied = 52000 ∧
      sacBalOf wTokB next.state.store wCtrl = sacBalOf wTokB env.state.store wCtrl ∧
      sacBalOf wTokA next.state.store wCtrl = sacBalOf wTokA env.state.store wCtrl ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env.state.store wAddrs.allParties ∧
      sumBalances wTokA next.state.store wAddrs.allParties = sumBalances wTokA env.state.store wAddrs.allParties := by
  intro env req
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hCond : (req.debtMarket.isFlashloanable && decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
      req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId ∧
      0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true := by
    unfold req wAddrs wMarket wSwap wPool wCtrl WAD; decide
  have hWfA0 := wStore_wellFormed wTokA (Or.inl rfl) env.state rfl rfl rfl
  have hWfB0 := wStore_wellFormed wTokB (Or.inr rfl) env.state rfl rfl rfl
  have hEnvFrames : env.state.auth.frames = ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := rfl
  have hEnvTrackers : InvokerAuth.expire env.state.auth.invokerTrackers = env.state.auth.invokerTrackers := rfl
  let debtMkt1 : PoolMarketState := { req.debtMarket with cash := req.debtMarket.cash - req.amount, totalBorrowed := req.debtMarket.totalBorrowed + req.amount }
  obtain ⟨e2, h2, h2Ctx, hWfB2, h2Auth, h2Ttl, h2NoS, h2Other⟩ :=
    invokeTransferWriteEmit_direct_ok env wPool "pool_borrow" [StellarAsset.intValue 1000]
      wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue 1000)
      (wCtx_permissive wCtrl wTokB) hWfB0 (by rw [hEnvFrames]; rfl) (by rw [hEnvFrames]; rfl) (by decide)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) hEnvTrackers rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  have hWfA2 : WellFormedSacToken wTokA wAddrs.allParties 600000 e2.state wInitBal :=
    hWfA0.of_other_contract_store h2NoS h2Ttl hWfB2.noRef fun slot hSlot => h2Other slot (by rw [hSlot]; decide) (by rw [hSlot]; decide)
  obtain ⟨e3, h3, h3Ctx, hWfB3, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    sacTransferOn_direct_ok wCtrl wSwap 1000 (by rw [h2Ctx]; exact wCtx_permissive wCtrl wTokB) hWfB2
      (by rw [h2Auth, hEnvFrames]; rfl) (by rw [h2Auth, hEnvFrames])
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl (by rw [h2Auth]; exact hEnvTrackers)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hWfA3 : WellFormedSacToken wTokA wAddrs.allParties 600000 e3.state wInitBal :=
    hWfA2.of_other_contract_store h3NoS h3Ttl hWfB3.noRef fun slot hSlot => h3Other slot (by rw [hSlot]; decide)
  let cbArgs : List RuntimeVal := [(StellarAsset.Address.contract wUser).value, .u64 (BitVec.ofNat 64 7),
    .contractAddress wTokB, StellarAsset.intValue 1000, StellarAsset.intValue 0, StellarAsset.intValue 1000, .contractAddress wCtrl]
  let cbInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_flash_position", cbArgs⟩
  let cbEntered := LedgerState.pushAuthFrame cbInv e3.state
  have hCbFrames : cbEntered.auth.frames = cbInv :: ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, h3Auth, h2Auth, hEnvFrames]
  have hCbTrackers : InvokerAuth.expire cbEntered.auth.invokerTrackers = cbEntered.auth.invokerTrackers := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, h3Auth, h2Auth,
      env, wEnv, wAuthWithGrants, InvokerAuth.pushTrackers, InvokerAuth.expire]
  have hCbWf3 : WellFormedSacToken wTokA wAddrs.allParties 600000 cbEntered wInitBal := by
    simpa [cbEntered, LedgerState.pushAuthFrame, h3NoS] using hWfA3.withAuth (e3.state.auth.pushFrame cbInv)
  obtain ⟨stCb1, hCbTr, hWfACb1, hCb1Auth, _, hCb1NoS, _⟩ :=
    nestedSacTransfer_direct_ok (ctx := e3.ctx) wSwap wCtrl 2000
      (by rw [h3Ctx, h2Ctx]; exact wCtx_permissive wCtrl wTokA) hCbWf3 (by rw [hCbFrames]; rfl) hCbFrames
      (by simp [cbInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl hCbTrackers
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hCbCall := ledgerCall_ok (st := e3.state) (callee := wSwap) (func := "execute_flash_position") (args := cbArgs)
    (by simp [LedgerState.State.activeFrames, h3NoS, h3Auth, h2Auth, hEnvFrames]; rfl)
    (by
      show (do nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000; pure RuntimeVal.void).run cbEntered = (.ok .void, stCb1)
      simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
      rw [show nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000 cbEntered = (.ok (), stCb1) from hCbTr]; rfl)
  let e4 : EnvState := { e3 with state := LedgerState.popAuthFrame stCb1 }
  have hCbInv : HostBridge.invokeContract e3 wSwap "execute_flash_position" cbArgs
      (do nestedSacTransfer e3.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000; pure RuntimeVal.void) = ok (.void, e4) := by
    unfold HostBridge.invokeContract HostBridge.liftHost; rw [hCbCall]; rfl
  have h4Auth : e4.state.auth = env.state.auth := by
    change stCb1.auth.popFrame = env.state.auth; rw [hCb1Auth]; change (e3.state.auth.pushFrame cbInv).popFrame = env.state.auth
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants, afterFailedChild_eq_self e3.state.auth (by rw [h3Auth, h2Auth]; exact hEnvTrackers), h3Auth, h2Auth]
  have h4NoS : e4.state.signedAuthorization = none := by simp [e4, LedgerState.popAuthFrame, hCb1NoS]
  have hWfA4 : WellFormedSacToken wTokA wAddrs.allParties 600000 e4.state (updateBal wInitBal wSwap wCtrl 2000) :=
    ⟨h4NoS, hWfACb1.ttlLive, hWfACb1.noRef, hWfACb1.noRefTtl, hWfACb1.hasAsset, hWfACb1.hasMeta, hWfACb1.hasBal⟩
  have hDepositEq : sacBalOf wTokA e4.state.store wCtrl - sacBalOf wTokA e3.state.store wCtrl = 2000 := by
    have hEff := (nestedSacTransfer_balance_effect hCbTr).2.2 (by decide)
    change sacBalOf wTokA stCb1.store wCtrl - sacBalOf wTokA e3.state.store wCtrl = 2000
    rw [hEff.2.1]; change sacBalOf wTokA e3.state.store wCtrl + 2000 - _ = _; omega
  obtain ⟨e5, h5, h5Ctx, _, h5Auth, _, h5NoS, _⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 2000
      (by change PermissiveCtx (withContractCtx e3.ctx wTokA) wTokA 600000; rw [h3Ctx, h2Ctx]; exact wCtx_permissive wCtrl wTokA) hWfA4
      (by rw [h4Auth, hEnvFrames]; rfl) (by rw [h4Auth, hEnvFrames]) (by decide) rfl (by rw [h4Auth]; exact hEnvTrackers)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let colMkt1 : PoolMarketState := { req.colMarket with cash := req.colMarket.cash + 2000, totalSupplied := req.colMarket.totalSupplied + 2000 }
  obtain ⟨e6, h6, h6Ctx, _, _, _, _, _⟩ :=
    invokeWriteEmit_ok e5 wPool "pool_supply" [StellarAsset.intValue 2000] poolMarketCodec ⟨1, wTokA⟩ colMkt1
      "pool_flash_supply" (StellarAsset.intValue 2000)
      (by rw [h5Ctx]; change ∀ slot, e3.ctx.storage.footprint slot = _; rw [h3Ctx, h2Ctx]; exact fun _ => rfl) h5NoS
      (by rw [h5Auth, h4Auth, hEnvFrames]; rfl) (by rw [h5Auth, h4Auth]; exact hEnvTrackers) (fun _ => by simp [poolMarketCodec])
  let nextAccount : AccountPositionState := { req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + 1000 }
  obtain ⟨e7, h7, _, _, _, _, _⟩ :=
    storageSetOn_ok e6 wCtrl controllerAccountCodec 7 nextAccount
      (by rw [h6Ctx, h5Ctx]; change ∀ slot, e3.ctx.storage.footprint slot = _; rw [h3Ctx, h2Ctx]; exact fun _ => rfl)
  obtain ⟨e8, h8, _, _, _⟩ := emitEventOn_spec e7 wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  have hOpenOk : decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt) = true := by unfold nextAccount req wAccount; decide
  have hHealthyOk : isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true := by
    unfold isHealthyUsdWad assetUsdWad nextAccount req wAccount WAD BPS; decide
  have hFlow : flashPositionFlow wAddrs (.contract wUser) env req = ok ((nextAccount, debtMkt1, colMkt1, 2000, 0), e8) := by
    unfold flashPositionFlow
    have h2' : invokeTransferWriteEmit env wAddrs.poolId "pool_borrow" [StellarAsset.intValue req.amount] req.debtTokenId
        (.contract wAddrs.poolId) (.contract wAddrs.controllerId) req.amount poolMarketCodec ⟨req.hubId, req.debtTokenId⟩
        debtMkt1 "pool_flash_borrow" (StellarAsset.intValue req.amount) = ok e2 := by simpa [req, wAddrs] using h2
    have h3' : sacTransferOn e2 req.debtTokenId (.contract wAddrs.controllerId) (.contract req.receiverId) req.amount = ok e3 := by simpa [req, wAddrs] using h3
    have hCb' : HostBridge.invokeContract e3 req.receiverId "execute_flash_position" [(StellarAsset.Address.contract wUser).value,
        .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId, StellarAsset.intValue req.amount,
        StellarAsset.intValue 0, StellarAsset.intValue req.amount, .contractAddress wAddrs.controllerId]
        (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract wAddrs.controllerId) req.colDelivered
            pure RuntimeVal.void) = ok (.void, e4) := by simpa [req, wAddrs] using hCbInv
    have h5' : sacTransferOn e4 req.colTokenId (.contract wAddrs.controllerId) (.contract wAddrs.poolId) 2000 = ok e5 := by simpa [req, wAddrs] using h5
    have h6' : invokeWriteEmit e5 wAddrs.poolId "pool_supply" [StellarAsset.intValue 2000] poolMarketCodec ⟨req.hubId, req.colTokenId⟩
        colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000) = ok e6 := by simpa [req, wAddrs] using h6
    have h7' : storageSetOn e6 wAddrs.controllerId controllerAccountCodec req.accountId nextAccount = ok e7 := by simpa [req, wAddrs] using h7
    have h8' : emitEventOn e7 wAddrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0) = ok e8 := by simpa [req, wAddrs] using h8
    have hDepReq : sacBalOf req.colTokenId e4.state.store wAddrs.controllerId - sacBalOf req.colTokenId e3.state.store wAddrs.controllerId = 2000 := by
      simpa [req, wAddrs] using hDepositEq
    have hMinOk : decide (req.minCollateral ≤ (2000 : Int)) = true := by unfold req; decide
    have hOpenReq : decide (0 < ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).collateral ∧
        0 < ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).debt) = true := by
      simpa [nextAccount, req] using hOpenOk
    have hHealthyReq : isHealthyUsdWad ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).collateral
        ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).debt
        ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).ltvBps
        req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true := by simpa [nextAccount, req] using hHealthyOk
    simp only [hAuth, hCond, requireCond_true, bind_ok]
    rw [h2', bind_ok, h3', bind_ok, hCb', bind_ok, hDepReq, hMinOk, requireCond_true, bind_ok,
      h5', bind_ok, h6', bind_ok, hOpenReq, requireCond_true, bind_ok, hHealthyReq, requireCond_true, bind_ok, h7', bind_ok, h8', bind_ok]
  have hSpec := flashPositionFlow_accounting_conservation_and_isolation wAddrs (.contract wUser) env e8 req nextAccount debtMkt1 colMkt1 2000 0
    wAddrs.allParties wAddrs_distinct wTokB_disjoint wTokA_disjoint (by decide) wAddrs_distinct (by w_party) (by w_party)
    (by simp [ProtocolAddrs.allParties, wAddrs, req]) hFlow
  exact ⟨nextAccount, debtMkt1, colMkt1, e8, hFlow,
    by unfold nextAccount req wAccount; decide, by unfold nextAccount req wAccount; decide,
    by unfold debtMkt1 req wMarket; decide, by unfold debtMkt1 req wMarket; decide,
    by unfold debtMkt1 req wMarket; decide, by unfold colMkt1 req wMarket; decide, by unfold colMkt1 req wMarket; decide,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1, hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1,
    hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1, hSpec.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.2.1⟩

end NonVacuity

end SorobanBridge.ProtocolFlows

#assert_module_standard_axioms
