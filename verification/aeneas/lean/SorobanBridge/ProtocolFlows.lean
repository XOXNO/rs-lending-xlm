import SorobanLean.SDK.StorageCodecs
import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.CrossContract
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import SorobanLeanAeneas.Rounding
import SorobanLeanAeneas.Tactics
import SorobanLeanAeneas.Patterns
import SorobanLeanAeneas.OzGuards
import FixedPoint
import Audit

namespace SorobanBridge.ProtocolFlows

open Aeneas Aeneas.Std Result SorobanLean.Host SorobanLean.SDK SorobanLean.SDK.StorageCodecs SorobanLeanAeneas
open SorobanLeanAeneas.HostBridge SorobanLeanAeneas.SacConservation SorobanLeanAeneas.CrossContract
open SorobanLeanAeneas.ConcreteWitness SorobanLeanAeneas.ResultLemmas SorobanLeanAeneas.Tactics SorobanLeanAeneas.Patterns

section ProtocolModel

def BPS : Int := 10000
def WAD : Int := 10^18
def BAD_DEBT_USD_THRESHOLD : Int := 5 * WAD
def assetUsdWad (amount priceWad : Int) (decimals : Nat) : Int := (amount * priceWad) / ((10 : Int) ^ decimals)
def usdWadToAsset (usdWad priceWad : Int) (decimals : Nat) : Int := (usdWad * ((10 : Int) ^ decimals)) / priceWad
def ceilDiv (num den : Int) : Int := (num + den - 1) / den

def isHealthyUsdWad (col debt : Int) (thresholdBps : Nat)
    (colPriceWad debtPriceWad : Int) (colDec debtDec : Nat) : Bool :=
  decide (assetUsdWad debt debtPriceWad debtDec * BPS ≤
    assetUsdWad col colPriceWad colDec * (thresholdBps : Int))

def isSocializableBadDebt (totalDebtUsdWad totalColUsdWad : Int) : Bool :=
  decide (totalDebtUsdWad > totalColUsdWad ∧ totalColUsdWad ≤ BAD_DEBT_USD_THRESHOLD)

def SWAP_FEE_CAP : Nat := 1000
def PPS_SCALE : Int := 10^15

structure ProtocolAddrs where
  userId : Auth.ContractId
  poolId : Auth.ContractId
  controllerId : Auth.ContractId
  swapAggregatorId : Auth.ContractId
  feeRecipientId : Auth.ContractId
  defindexId : Auth.ContractId
  deriving DecidableEq, Repr

def ProtocolAddrs.fiveParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId]

def ProtocolAddrs.allParties (a : ProtocolAddrs) : List Auth.ContractId :=
  [a.userId, a.poolId, a.controllerId, a.swapAggregatorId, a.feeRecipientId, a.defindexId]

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

def TokenDisjointFromContracts (a : ProtocolAddrs) (tokenId : Auth.ContractId) : Prop :=
  tokenId ≠ a.poolId ∧ tokenId ≠ a.controllerId ∧ tokenId ≠ a.swapAggregatorId ∧ tokenId ≠ a.defindexId

structure MarketKey where
  hubId : Nat
  assetId : Auth.ContractId
  deriving DecidableEq, Repr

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

def swapFeeCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "AdminFee".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

def swapReferralFeeCodec : Storage.Codec (Nat × Auth.ContractId) RuntimeVal Int RuntimeVal HostError where
  encodeKey p := .vector [.symbol "ReferralFee".toUTF8, .u64 (BitVec.ofNat 64 p.1), .contractAddress p.2]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

def swapReservedTotalCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "ReservedTotal".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

def blendPoolApprovedCodec : Storage.Codec Auth.ContractId RuntimeVal Bool RuntimeVal HostError where
  encodeKey pool := .vector [.symbol "BlendPool".toUTF8, .contractAddress pool]
  encodeValue approved := .bool approved
  decodeValue | .bool b => .ok b | _ => .error HostError.unexpectedType

/-- Production `SessionKey::FlashLoanOngoing` (`contracts/controller/src/storage/account.rs`): a
unit `#[contracttype]` variant, encoded as a one-symbol vector, kept in controller **temporary**
storage. -/
def flashGuardCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal HostError where
  encodeKey _ := StorageCodecs.taggedKey "FlashLoanOngoing" []
  encodeValue active := .bool active
  decodeValue | .bool b => .ok b | _ => .error HostError.unexpectedType

theorem swapFeeCodec_ne_reservedTotal {t1 t2 : Auth.ContractId} :
    swapFeeCodec.encodeKey t1 ≠ swapReservedTotalCodec.encodeKey t2 :=
  tagged_ne_of_tag_ne _ _ (by decide)

theorem swapFeeCodec_ne_referralFee {t1 : Auth.ContractId} {p : Nat × Auth.ContractId} :
    swapFeeCodec.encodeKey t1 ≠ swapReferralFeeCodec.encodeKey p :=
  tagged_ne_of_tag_ne _ _ (by decide)

theorem swapReferralFeeCodec_ne_reservedTotal {p : Nat × Auth.ContractId} {t : Auth.ContractId} :
    swapReferralFeeCodec.encodeKey p ≠ swapReservedTotalCodec.encodeKey t :=
  tagged_ne_of_tag_ne _ _ (by decide)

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
  cases c
  · cases (Prod.mk.inj h).1
  · exact ⟨rfl, (Prod.mk.inj h).2.symm⟩

def vaultAccountCodec : Storage.Codec StellarAsset.Address RuntimeVal Nat RuntimeVal HostError where
  encodeKey vault := .vector [.symbol "VaultAccount".toUTF8, vault.value]
  encodeValue aid := .u64 (BitVec.ofNat 64 aid)
  decodeValue | .u64 v => .ok v.toNat | _ => .error HostError.unexpectedType

theorem vaultAccountCodec_encodeKey_injective {v₁ v₂ : StellarAsset.Address}
    (h : vaultAccountCodec.encodeKey v₁ = vaultAccountCodec.encodeKey v₂) : v₁ = v₂ :=
  (KeyCodec.tagged1 "VaultAccount" KeyCodec.address).injective h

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

/-! ### `#[when_not_paused]` (`stellar_contract_utils::pausable`, controller `lib.rs`)

OZ `when_not_paused` runs before the entrypoint body and reads `Paused` from the controller's
instance storage; `withdraw`, `repay` and `liquidate` are not gated. -/

/-- The controller's `#[when_not_paused]` guard: `OzGuards.whenNotPaused` in the controller's
context. -/
def requireNotPaused (addrs : ProtocolAddrs) (env : EnvState) : Result Unit := do
  let _ ← OzGuards.whenNotPaused (withContractEnv env addrs.controllerId)
  ok ()

/-- The `Paused` slot of the controller's instance storage. -/
abbrev controllerPausedSlot (ctrl : Auth.ContractId) : Storage.Slot Auth.ContractId RuntimeVal :=
  ⟨ctrl, .instance, SorobanLean.OpenZeppelin.Pausable.pausedKey⟩

/-- While the controller is paused, every gated entrypoint aborts before any effect. -/
theorem requireNotPaused_blocked (addrs : ProtocolAddrs) (env : EnvState)
    (hPaused : SorobanLean.OpenZeppelin.Pausable.paused
      (withContractEnv env addrs.controllerId).ctx env.state = .ok true) :
    requireNotPaused addrs env = fail .panic := by
  unfold requireNotPaused
  simp [OzGuards.whenNotPaused_fail_of_paused hPaused]

theorem requireNotPaused_of_absent {addrs : ProtocolAddrs} {env : EnvState}
    (hAbsent : env.state.store (controllerPausedSlot addrs.controllerId) = none) :
    requireNotPaused addrs env = ok () := by
  unfold requireNotPaused
  rw [OzGuards.whenNotPaused_of_absent (by
    simp [Storage.valueAt, withContractEnv, withContractCtx, Storage.Context.slot, hAbsent]), bind_ok]

private theorem okOrPanic_requireNotPaused (addrs : ProtocolAddrs) (env : EnvState) :
    OkOrPanic (requireNotPaused addrs env) := by
  unfold requireNotPaused OzGuards.whenNotPaused HostBridge.liftHost
  split <;> simp [OkOrPanic]


local macro "step_notpaused" : tactic =>
  `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireNotPaused _ _) (fun _ => ?_))
local macro "step_auth" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireAuth _ _) (fun _ => ?_))
local macro "step_cond" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireCond _) (fun _ => ?_))
local macro "step_sac" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_sacTransferOn _ _ _ _ _) (fun _ => ?_))
local macro "step_grant" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_addInvokerTransferGrant _ _ _ _ _) (fun _ => ?_))
local macro "step_we" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_invokeWriteEmit _ _ _ _ _ _ _ _ _) (fun _ => ?_))
local macro "step_twe" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_invokeTransferWriteEmit _ _ _ _ _ _ _ _ _ _ _ _ _) (fun _ => ?_))
local macro "step_get" : tactic => `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_storageGetOn _ _ _ _) (fun _ => ?_))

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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (controllerSupplyFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold controllerSupplyFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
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
    (∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue amount, false, true⟩]) ∧
    (recipient ≠ addrs.poolId → recipient ≠ addrs.controllerId → recipient ≠ addrs.swapAggregatorId →
      sacBalOf tokenId next.state.store addrs.poolId = sacBalOf tokenId env.state.store addrs.poolId - amount ∧
      sacBalOf tokenId next.state.store addrs.controllerId = sacBalOf tokenId env.state.store addrs.controllerId ∧
      sacBalOf tokenId next.state.store addrs.swapAggregatorId = sacBalOf tokenId env.state.store addrs.swapAggregatorId) := by
  unfold poolOutControllerFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hGuard, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hHealthy, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Eff, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h3 h4
  refine ⟨requireCond_eq_ok hGuard, rfl, rfl, requireCond_eq_ok hHealthy, ?_,
    fun slot hNT hNonSac hNonPool hNonCtrl => ?_, hTailEv, fun hRP hRC hRS => ?_⟩
  · rw [sumBalances_congr fun p _ => hTailBal tokenId hTok.2.1 p,
      h2Sum addrs.fiveParties (addrs.fiveParties_nodup hDist) (by simp [ProtocolAddrs.fiveParties]) hRecIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 tokenId p]
  · rw [hTailSlot slot hNonCtrl, h2Slot slot hNT hNonSac hNonPool, HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]
  · have hEff := h2Eff hRP.symm
    exact ⟨by rw [hTailBal tokenId hTok.2.1 addrs.poolId, hEff.1, requireAuth_preserves_sacBal h1],
      by rw [hTailBal tokenId hTok.2.1 addrs.controllerId, hEff.2.2 addrs.controllerId (dist_PC hDist).symm hRC.symm, requireAuth_preserves_sacBal h1],
      by rw [hTailBal tokenId hTok.2.1 addrs.swapAggregatorId, hEff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm hRS.symm, requireAuth_preserves_sacBal h1]⟩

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
  obtain ⟨hGuard, _, rfl, hH, hSum, hIso, hEv, _⟩ := poolOutControllerFlow_spec hDist hTok hRecIn hFlow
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
    Result ((PoolMarketState × AccountPositionState) × EnvState) := do
  let () ← requireNotPaused addrs env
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
  apply HostBridge.runAtomic_fail_rolls_back; unfold controllerBorrowFlow poolOutControllerFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem controllerBorrowFlow_unhealthy_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : BorrowRequest)
    (hUnhealthy : ({ req.account with debt := req.account.debt + req.amount } :
      AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (controllerBorrowFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold controllerBorrowFlow poolOutControllerFlow; step_notpaused; step_auth; step_cond; step_twe
  simp [hUnhealthy]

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
  unfold controllerBorrowFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨hGuard, _, rfl, hH, hSum, hIso, hEv, _⟩ := poolOutControllerFlow_spec hDist hTok hRecIn hFlow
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
  referralId : Nat := 0
  referralFeeBps : Nat := 0
  prevRefFeeAccrued : Int := 0
  prevReservedTotal : Int := 0
  venueId : Auth.ContractId := 0#256
  coMingleReserves : Bool := false

def SWAP_SLIPPAGE_ERR : UInt32 := 1001
def SWAP_SAME_TOKEN_ERR : UInt32 := 1002
def SWAP_SPENT_MISMATCH_ERR : UInt32 := 1003
def SWAP_FEE_TOO_HIGH_ERR : UInt32 := 1004
def SWAP_ZERO_OUTPUT_ERR : UInt32 := 1005

private def mockSwapAggregatorClassicBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : SwapRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
  let fee := swapFeeAmount req.amountIn req.feeBps
  nestedSacTransfer baseCtx req.tokenIn (.contract req.trader) (.contract addrs.swapAggregatorId) req.amountIn
  nestedSacTransfer baseCtx req.tokenIn (.contract addrs.swapAggregatorId) (.contract addrs.feeRecipientId) fee
  nestedStorageSet baseCtx addrs.swapAggregatorId swapFeeCodec req.tokenIn (req.prevFeeAccrued + fee)
  let () ← (if req.amountOut < req.minOut then throw (.contractError SWAP_SLIPPAGE_ERR) else pure ())
  nestedSacTransfer baseCtx req.tokenOut (.contract addrs.swapAggregatorId) (.contract req.recipient) req.amountOut
  nestedEmitEvent addrs.swapAggregatorId [.symbol "swap".toUTF8] (StellarAsset.intValue req.amountOut)
  pure (StellarAsset.intValue req.amountOut)

/-- Upgraded SwapAggregator body (`execute/mod.rs`, `fees.rs`, `storage.rs`, `venues/mod.rs`):
enforces `sender.require_auth()`, `tokenIn ≠ tokenOut`, exact measured input/spent delta
(`spent == amount_in`), `FEE_CAP` bound (`static + referral ≤ 1000`), co-mingled `AdminFee`/
`ReferralFee`/`ReservedTotal` storage accounting alongside router SAC balance, and slippage gate. -/
def mockSwapAggregatorReserveBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : SwapRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal := do
  nestedRequireAuth baseCtx (.contract req.trader)
  requireHostCond (decide (req.tokenIn ≠ req.tokenOut)) SWAP_SAME_TOKEN_ERR
  requireHostCond (decide (0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut)) SWAP_ZERO_OUTPUT_ERR
  requireHostCond (decide (req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP)) SWAP_FEE_TOO_HIGH_ERR
  requireHostCond (decide (req.venueId ≠ addrs.swapAggregatorId ∧ req.venueId ≠ req.trader ∧
    req.venueId ≠ req.recipient ∧ req.trader ≠ addrs.swapAggregatorId ∧ req.recipient ≠ addrs.swapAggregatorId))
    SWAP_SAME_TOKEN_ERR
  let st0 ← getHostState
  let beforePull := sacBalOf req.tokenIn st0.store addrs.swapAggregatorId
  nestedSacTransfer baseCtx req.tokenIn (.contract req.trader) (.contract addrs.swapAggregatorId) req.amountIn
  let st1 ← getHostState
  let creditedIn := sacBalOf req.tokenIn st1.store addrs.swapAggregatorId - beforePull
  requireHostCond (decide (creditedIn = req.amountIn ∧ 0 < creditedIn)) SWAP_SPENT_MISMATCH_ERR
  let balInBefore := sacBalOf req.tokenIn st1.store addrs.swapAggregatorId
  let balOutBefore := sacBalOf req.tokenOut st1.store addrs.swapAggregatorId
  nestedSacTransfer baseCtx req.tokenIn (.contract addrs.swapAggregatorId) (.contract req.venueId) req.amountIn
  nestedSacTransfer baseCtx req.tokenOut (.contract req.venueId) (.contract addrs.swapAggregatorId) req.amountOut
  let st2 ← getHostState
  let spent := balInBefore - sacBalOf req.tokenIn st2.store addrs.swapAggregatorId
  let received := sacBalOf req.tokenOut st2.store addrs.swapAggregatorId - balOutBefore
  requireHostCond (decide (spent = req.amountIn ∧ 0 < received)) SWAP_SPENT_MISMATCH_ERR
  let staticFee := swapFeeAmount received req.feeBps
  let refFee := if req.referralId = 0 then 0 else swapFeeAmount received req.referralFeeBps
  let totalFee := staticFee + refFee
  let payout := received - totalFee
  let () ← (if staticFee > 0 then
    nestedStorageSet baseCtx addrs.swapAggregatorId swapFeeCodec req.tokenOut (req.prevFeeAccrued + staticFee)
  else pure ())
  let () ← (if refFee > 0 then
    nestedStorageSet baseCtx addrs.swapAggregatorId swapReferralFeeCodec
      (req.referralId, req.tokenOut) (req.prevRefFeeAccrued + refFee)
  else pure ())
  let () ← (if totalFee > 0 then
    nestedStorageSet baseCtx addrs.swapAggregatorId swapReservedTotalCodec req.tokenOut
      (req.prevReservedTotal + totalFee)
  else pure ())
  requireHostCond (decide (req.minOut ≤ payout ∧ 0 < payout)) SWAP_SLIPPAGE_ERR
  nestedSacTransfer baseCtx req.tokenOut (.contract addrs.swapAggregatorId) (.contract req.recipient) payout
  nestedEmitEvent addrs.swapAggregatorId [.symbol "swap".toUTF8] (StellarAsset.intValue payout)
  pure (StellarAsset.intValue payout)

def mockSwapAggregatorBody (addrs : ProtocolAddrs) (baseCtx : LedgerState.Context)
    (req : SwapRequest) : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
  if req.coMingleReserves then mockSwapAggregatorReserveBody addrs baseCtx req
  else mockSwapAggregatorClassicBody addrs baseCtx req

def mockSwapAggregatorExecute (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    Result ((Int × Int) × EnvState) := do
  let () ← requireCond (!req.coMingleReserves &&
    decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut))
  let res ← HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
    [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut] (mockSwapAggregatorBody addrs env.ctx req)
  ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), res.2)

theorem okOrPanic_mockSwapAggregator_exact (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    (∃ e, mockSwapAggregatorExecute addrs env req = ok ((swapFeeAmount req.amountIn req.feeBps, req.amountOut), e)) ∨
    mockSwapAggregatorExecute addrs env req = fail .panic := by
  unfold mockSwapAggregatorExecute
  by_cases hB : (!req.coMingleReserves &&
      decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut)) = true
  · simp only [hB, requireCond_true, bind_ok]
    rcases okOrPanic_invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut] (mockSwapAggregatorBody addrs env.ctx req) with ⟨r, hInv⟩ | hInv
    · exact Or.inl ⟨r.2, by simp [hInv]⟩
    · exact Or.inr (by simp [hInv])
  · have hBF : (!req.coMingleReserves &&
        decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut)) = false :=
      Bool.eq_false_iff.mpr hB
    exact Or.inr (by rw [hBF]; simp)

/-- When `amountOut < minOut`, `mockSwapAggregatorBody` throws `.contractError 1001` and rolls back. -/
theorem mockSwapAggregatorExecute_slippage_fails (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    mockSwapAggregatorExecute addrs env req = .fail .panic := by
  unfold mockSwapAggregatorExecute
  by_cases hB : (!req.coMingleReserves &&
      decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut)) = true
  · have hClassic : req.coMingleReserves = false := by
      rw [Bool.and_eq_true] at hB; cases hCM : req.coMingleReserves <;> simp_all
    simp only [hB, requireCond_true, bind_ok]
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
            exfalso; unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody at hRun
            rw [hClassic] at hRun; simp only [Bool.false_eq_true, ↓reduceIte] at hRun
            obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun
            obtain ⟨⟨⟩, _, _, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, _, hThrow, _⟩ := exceptState_bind_ok hRun
            rw [ite_eq_left hSlip] at hThrow
            dsimp only [throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk, Pure.pure, StateT.pure] at hThrow
            cases (Prod.mk.inj hThrow).1
    simp [hInvFail]
  · have hBF : (!req.coMingleReserves &&
        decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut)) = false :=
      Bool.eq_false_iff.mpr hB
    rw [hBF]; simp

theorem mockSwapAggregator_slippage_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSlip : req.amountOut < req.minOut) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_fail_rolls_back (mockSwapAggregatorExecute_slippage_fails addrs env req hSlip)

theorem mockSwapAggregator_fee_cap_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hOver : req.feeBps > SWAP_FEE_CAP) :
    HostBridge.runAtomic (mockSwapAggregatorExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  have hFalse : (!req.coMingleReserves &&
      decide (0 < req.amountIn ∧ 0 < req.minOut ∧ req.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ req.amountOut)) = false := by
    simp only [Bool.and_eq_false_iff, decide_eq_false_iff_not]; right; omega
  simp only [Bool.decide_and] at hFalse
  unfold mockSwapAggregatorExecute; simp [hFalse]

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
  have hCondB := requireCond_eq_ok hCond; rw [Bool.and_eq_true] at hCondB
  have hClassic : req.coMingleReserves = false := by cases hCM : req.coMingleReserves <;> simp_all
  have ⟨hPosIn, hPosMin, hCap, hNonnegOut⟩ := of_decide_eq_true hCondB.2
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody at hRun
  rw [hClassic] at hRun; simp only [Bool.false_eq_true, ↓reduceIte] at hRun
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

/-- Fee bucket selector for `claim_fee_bucket` (`contracts/swap-aggregator/src/fees.rs:21-24`). -/
inductive SwapFeeBucketKind where
  | admin
  | referral (id : Nat)
  deriving DecidableEq, Repr

/-- `claim_fee_bucket` (`fees.rs:121-139` & `storage.rs:147-154`):
requires caller auth, clears the bucket and decrements `ReservedTotal(tok)` **before**
transferring `amount` from `swapAggregatorId` to `recipient`. -/
def swapClaimFeeBucketFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (kind : SwapFeeBucketKind) (tokenId recipient : Auth.ContractId) :
    Result (Int × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (recipient ≠ addrs.swapAggregatorId))
  let amtOpt ← match kind with
    | .admin => storageGetOn e1 addrs.swapAggregatorId swapFeeCodec tokenId
    | .referral id => storageGetOn e1 addrs.swapAggregatorId swapReferralFeeCodec (id, tokenId)
  let amt := amtOpt.getD 0
  if amt > 0 then
    let resOpt ← storageGetOn e1 addrs.swapAggregatorId swapReservedTotalCodec tokenId
    let reserved := resOpt.getD 0
    let () ← requireCond (decide (amt ≤ reserved))
    let e2 ← match kind with
      | .admin => storageRemoveOn e1 addrs.swapAggregatorId swapFeeCodec tokenId
      | .referral id => storageRemoveOn e1 addrs.swapAggregatorId swapReferralFeeCodec (id, tokenId)
    let e3 ← if reserved - amt = 0 then
        storageRemoveOn e2 addrs.swapAggregatorId swapReservedTotalCodec tokenId
      else
        storageSetOn e2 addrs.swapAggregatorId swapReservedTotalCodec tokenId (reserved - amt)
    let e4 ← sacTransferOn e3 tokenId (.contract addrs.swapAggregatorId) (.contract recipient) amt
    ok (amt, e4)
  else
    ok (0, e1)

theorem swapClaimFeeBucket_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (kind : SwapFeeBucketKind)
    (tokenId recipient : Auth.ContractId)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (fun e k => swapClaimFeeBucketFlow addrs (.account caller) e k tokenId recipient)
      env kind = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env kind _ noSigned nonempty wrong

theorem swapClaimFeeBucket_preserves_reserves_and_idempotent (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (kind : SwapFeeBucketKind)
    (tokenId recipient : Auth.ContractId) (claimed : Int) (parties : List Auth.ContractId)
    (hTok : TokenDisjointFromContracts addrs tokenId)
    (hNodup : parties.Nodup) (hSwIn : addrs.swapAggregatorId ∈ parties) (hRecIn : recipient ∈ parties)
    (hClaim : swapClaimFeeBucketFlow addrs caller env kind tokenId recipient = ok (claimed, next)) :
    0 ≤ claimed ∧
    sumBalances tokenId next.state.store parties = sumBalances tokenId env.state.store parties ∧
    (∀ prevRes, (storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok (some prevRes) ∨
        (storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok none ∧ prevRes = 0)) →
      prevRes ≤ sacBalOf tokenId env.state.store addrs.swapAggregatorId →
      prevRes - claimed ≤ sacBalOf tokenId next.state.store addrs.swapAggregatorId) ∧
    (0 < claimed →
      next.state.store ⟨addrs.swapAggregatorId, .persistent, match kind with
        | .admin => swapFeeCodec.encodeKey tokenId
        | .referral id => swapReferralFeeCodec.encodeKey (id, tokenId)⟩ = none ∧
      ∀ caller2 claimed2 next2,
        swapClaimFeeBucketFlow addrs caller2 next kind tokenId recipient = ok (claimed2, next2) →
        claimed2 = 0 ∧
        (∀ tok p, sacBalOf tok next2.state.store p = sacBalOf tok next.state.store p) ∧
        next2.state.store ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey tokenId⟩ =
          next.state.store ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey tokenId⟩) := by
  unfold swapClaimFeeBucketFlow at hClaim
  obtain ⟨e1, h1, hClaim⟩ := result_bind_ok hClaim
  obtain ⟨⟨⟩, hRecNe, hClaim⟩ := result_bind_ok hClaim
  have hRecNe' : recipient ≠ addrs.swapAggregatorId := of_decide_eq_true (requireCond_eq_ok hRecNe)
  obtain ⟨amtOpt, hGet, hClaim⟩ := result_bind_ok hClaim
  have h1Ctx : e1.ctx = env.ctx := HostBridge.requireAuth_preserves_ctx h1
  have h1Bal : ∀ tok p, sacBalOf tok e1.state.store p = sacBalOf tok env.state.store p :=
    fun tok p => requireAuth_preserves_sacBal h1 tok p
  have h1NonTemp : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → e1.state.store slot = env.state.store slot :=
    fun slot hNT => HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT
  by_cases hPos : amtOpt.getD 0 > 0
  · simp only [hPos, ↓reduceIte] at hClaim
    obtain ⟨resOpt, hResGet, hClaim⟩ := result_bind_ok hClaim
    obtain ⟨⟨⟩, hLeRes, hClaim⟩ := result_bind_ok hClaim
    have hLeRes' : amtOpt.getD 0 ≤ resOpt.getD 0 := of_decide_eq_true (requireCond_eq_ok hLeRes)
    obtain ⟨e2, hRem, hClaim⟩ := result_bind_ok hClaim
    obtain ⟨e3, hResUpd, hClaim⟩ := result_bind_ok hClaim
    obtain ⟨e4, hTr, hRet⟩ := result_bind_ok hClaim
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
    have hE2Ctx : e2.ctx = env.ctx := by
      cases kind <;> exact (storageRemoveOn_preserves_ctx hRem).trans h1Ctx
    have hE3Ctx : e3.ctx = env.ctx := by
      by_cases hZero : resOpt.getD 0 - amtOpt.getD 0 = 0
      · simp only [hZero, ↓reduceIte] at hResUpd; exact (storageRemoveOn_preserves_ctx hResUpd).trans hE2Ctx
      · simp only [hZero, ↓reduceIte] at hResUpd; exact (storageSetOn_preserves_ctx hResUpd).trans hE2Ctx
    have hE2Bal : ∀ p, sacBalOf tokenId e2.state.store p = sacBalOf tokenId e1.state.store p := fun p => by
      cases kind <;> exact storageRemoveOn_preserves_sacBal hTok.2.2.1.symm hRem p
    have hE3Bal : ∀ p, sacBalOf tokenId e3.state.store p = sacBalOf tokenId e2.state.store p := fun p => by
      by_cases hZero : resOpt.getD 0 - amtOpt.getD 0 = 0
      · simp only [hZero, ↓reduceIte] at hResUpd; exact storageRemoveOn_preserves_sacBal hTok.2.2.1.symm hResUpd p
      · simp only [hZero, ↓reduceIte] at hResUpd; exact storageSetOn_preserves_sacBal hTok.2.2.1.symm hResUpd p
    have hTrEff := (sacTransferOn_balance_effect hTr).2.2 hRecNe'.symm
    have hSum : sumBalances tokenId e4.state.store parties = sumBalances tokenId env.state.store parties := by
      rw [sacTransferOn_conserves_sum hNodup hSwIn hRecIn hTr,
        sumBalances_congr fun p _ => hE3Bal p, sumBalances_congr fun p _ => hE2Bal p,
        sumBalances_congr fun p _ => h1Bal tokenId p]
    have hResGetEnv : storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok resOpt := by
      have hCongr : storageGetOn e1 addrs.swapAggregatorId swapReservedTotalCodec tokenId =
          storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId := by
        unfold storageGetOn
        exact HostBridge.storageGet_congr_slot (by simp [withContractEnv, withContractCtx, h1Ctx])
          (h1NonTemp _ (by simp [withContractEnv, withContractCtx, Storage.Context.slot]))
      exact hCongr.symm.trans hResGet
    let bKey : RuntimeVal := match kind with
      | .admin => swapFeeCodec.encodeKey tokenId
      | .referral id => swapReferralFeeCodec.encodeKey (id, tokenId)
    have hCleared : e4.state.store ⟨addrs.swapAggregatorId, .persistent, bKey⟩ = none := by
      rw [sacTransferOn_preserves_non_sac_slots hTr _ (by simp)
            (fun _ hEq => hTok.2.2.1 (congrArg Storage.Slot.contract hEq).symm)]
      have hNeRes : (⟨addrs.swapAggregatorId, .persistent, bKey⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey tokenId⟩ := fun hEq => by
        injection hEq with _ _ hK; cases kind <;> [exact swapFeeCodec_ne_reservedTotal hK; exact swapReferralFeeCodec_ne_reservedTotal hK]
      have hE3Eq : e3.state.store ⟨addrs.swapAggregatorId, .persistent, bKey⟩ =
          e2.state.store ⟨addrs.swapAggregatorId, .persistent, bKey⟩ := by
        by_cases hZero : resOpt.getD 0 - amtOpt.getD 0 = 0 <;> simp only [hZero, ↓reduceIte] at hResUpd
        · exact storageRemoveOn_preserves_other_slots hResUpd _ hNeRes
        · exact storageSetOn_preserves_other_slots hResUpd _ hNeRes
      rw [hE3Eq]; cases kind <;> exact storageRemoveOn_clears_slot hRem
    refine ⟨by omega, hSum, fun prevRes hPrev hBal => ?_, fun _ => ⟨by cases kind <;> exact hCleared, fun caller2 claimed2 next2 hClaim2 => ?_⟩⟩
    · have hPrevEq : resOpt.getD 0 = prevRes := by
        rcases hPrev with hEq | ⟨hEq, rfl⟩ <;> (rw [hEq] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl)
      rw [hTrEff.1, hE3Bal, hE2Bal, h1Bal]; omega
    · unfold swapClaimFeeBucketFlow at hClaim2
      obtain ⟨e1', h1', hClaim2⟩ := result_bind_ok hClaim2
      obtain ⟨⟨⟩, _, hClaim2⟩ := result_bind_ok hClaim2
      obtain ⟨amt2Opt, hGet2, hClaim2⟩ := result_bind_ok hClaim2
      have h1'NT : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
          slot.durability ≠ .temporary → e1'.state.store slot = e4.state.store slot :=
        fun slot hNT => HostBridge.requireAuth_preserves_non_temp_slots h1' slot hNT
      have hSlotNone : e1'.state.store ⟨addrs.swapAggregatorId, .persistent, bKey⟩ = none := by
        rw [h1'NT _ (by simp)]; exact hCleared
      have hAmt2None : amt2Opt = none := by
        cases kind <;> exact storageGetOn_eq_none_of_slot_none hSlotNone hGet2
      rw [hAmt2None] at hClaim2
      simp only [show ¬ ((Option.getD none 0 : Int) > 0) by decide, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hClaim2
      obtain ⟨rfl, rfl⟩ := hClaim2
      exact ⟨rfl, fun tok p => requireAuth_preserves_sacBal h1' tok p, h1'NT _ (by simp)⟩
  · simp only [hPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hClaim
    obtain ⟨rfl, rfl⟩ := hClaim
    refine ⟨le_refl 0, sumBalances_congr fun p _ => h1Bal tokenId p,
      fun prevRes _ hBal => by rw [h1Bal]; omega, fun hLt => absurd hLt (by decide)⟩

/-- `sweep_balance` (`contracts/swap-aggregator/src/lib.rs:190-204`):
requires caller auth, reads `ReservedTotal(tok)` and transfers only `sacBal - reserved`
when `sacBal > reserved`, strictly preserving `sacBal ≥ ReservedTotal` and leaving all
`AdminFee`, `ReferralFee`, and `ReservedTotal` storage slots untouched. -/
def swapSweepBalanceFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (tokenId recipient : Auth.ContractId) : Result (Int × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (recipient ≠ addrs.swapAggregatorId))
  let resOpt ← storageGetOn e1 addrs.swapAggregatorId swapReservedTotalCodec tokenId
  let reserved := resOpt.getD 0
  let () ← requireCond (decide (0 ≤ reserved))
  let bal := sacBalOf tokenId e1.state.store addrs.swapAggregatorId
  if bal > reserved then
    let excess := bal - reserved
    let e2 ← sacTransferOn e1 tokenId (.contract addrs.swapAggregatorId) (.contract recipient) excess
    ok (excess, e2)
  else
    ok (0, e1)

theorem swapSweepBalance_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (tokenId recipient : Auth.ContractId)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (fun e t => swapSweepBalanceFlow addrs (.account caller) e t recipient)
      env tokenId = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env tokenId _ noSigned nonempty wrong

theorem swapSweepBalance_preserves_reserves (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (tokenId recipient : Auth.ContractId)
    (swept : Int) (parties : List Auth.ContractId)
    (_hTok : TokenDisjointFromContracts addrs tokenId)
    (hNodup : parties.Nodup) (hSwIn : addrs.swapAggregatorId ∈ parties) (hRecIn : recipient ∈ parties)
    (hSweep : swapSweepBalanceFlow addrs caller env tokenId recipient = ok (swept, next)) :
    0 ≤ swept ∧
    sumBalances tokenId next.state.store parties = sumBalances tokenId env.state.store parties ∧
    (∀ reserved, (storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok (some reserved) ∨
        (storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok none ∧ reserved = 0)) →
      reserved ≤ sacBalOf tokenId env.state.store addrs.swapAggregatorId →
      reserved ≤ sacBalOf tokenId next.state.store addrs.swapAggregatorId) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩) →
      next.state.store slot = env.state.store slot) := by
  unfold swapSweepBalanceFlow at hSweep
  obtain ⟨e1, h1, hSweep⟩ := result_bind_ok hSweep
  obtain ⟨⟨⟩, hRecNe, hSweep⟩ := result_bind_ok hSweep
  have hRecNe' : recipient ≠ addrs.swapAggregatorId := of_decide_eq_true (requireCond_eq_ok hRecNe)
  obtain ⟨resOpt, hResGet, hSweep⟩ := result_bind_ok hSweep
  obtain ⟨⟨⟩, hResNonneg, hSweep⟩ := result_bind_ok hSweep
  have h1Ctx := HostBridge.requireAuth_preserves_ctx h1
  have h1Bal : ∀ tok p, sacBalOf tok e1.state.store p = sacBalOf tok env.state.store p :=
    fun tok p => requireAuth_preserves_sacBal h1 tok p
  have h1NT : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability ≠ .temporary → e1.state.store slot = env.state.store slot :=
    fun slot hNT => HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT
  have hResGetEnv : storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId = ok resOpt := by
    have hCongr : storageGetOn e1 addrs.swapAggregatorId swapReservedTotalCodec tokenId =
        storageGetOn env addrs.swapAggregatorId swapReservedTotalCodec tokenId := by
      unfold storageGetOn
      exact HostBridge.storageGet_congr_slot (by simp [withContractEnv, withContractCtx, h1Ctx])
        (h1NT _ (by simp [withContractEnv, withContractCtx, Storage.Context.slot]))
    exact hCongr.symm.trans hResGet
  by_cases hGt : sacBalOf tokenId e1.state.store addrs.swapAggregatorId > resOpt.getD 0
  · simp only [hGt, ↓reduceIte] at hSweep
    obtain ⟨e2, hTr, hRet⟩ := result_bind_ok hSweep
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
    have hTrEff := (sacTransferOn_balance_effect hTr).2.2 hRecNe'.symm
    refine ⟨by omega, ?_, fun reserved hPrev _ => ?_, fun slot hNT hNonSac => ?_⟩
    · rw [sacTransferOn_conserves_sum hNodup hSwIn hRecIn hTr, sumBalances_congr fun p _ => h1Bal tokenId p]
    · have hPrevEq : resOpt.getD 0 = reserved := by
        rcases hPrev with hSome | ⟨hNone, rfl⟩
        · rw [hSome] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
        · rw [hNone] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
      rw [hTrEff.1]; omega
    · rw [sacTransferOn_preserves_non_sac_slots hTr slot hNT hNonSac, h1NT slot hNT]
  · simp only [hGt, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hSweep
    obtain ⟨rfl, rfl⟩ := hSweep
    exact ⟨le_refl 0, sumBalances_congr fun p _ => h1Bal tokenId p,
      fun _ _ hBal => by rw [h1Bal]; exact hBal, fun slot hNT _ => h1NT slot hNT⟩

/-! ### 3.1b Upgraded Co-Mingled Reserve SwapAggregator, `claim_fee_bucket`, & `sweep_balance` -/

/-- Execute `mockSwapAggregatorBody` with `coMingleReserves = true`, modeling the real
`swap-aggregator` reserve accounting: `sender.require_auth()`, `tokenIn ≠ tokenOut`, exact
measured delta (`spent == amount_in`), `FEE_CAP`, and co-mingled `AdminFee`/`ReferralFee`/
`ReservedTotal` storage tracking alongside router SAC balance. -/
def swapAggregatorReserveExecute (addrs : ProtocolAddrs) (env : EnvState) (req : SwapRequest) :
    Result ((Int × Int × Int) × EnvState) := do
  let req' : SwapRequest := { req with coMingleReserves := true }
  let () ← requireCond (decide (0 < req'.amountIn ∧ 0 < req'.minOut ∧ 0 < req'.amountOut ∧
    req'.feeBps + req'.referralFeeBps ≤ SWAP_FEE_CAP ∧
    req'.tokenIn ≠ req'.tokenOut ∧
    req'.venueId ≠ addrs.swapAggregatorId ∧ req'.venueId ≠ req'.trader ∧
    req'.venueId ≠ req'.recipient ∧ req'.trader ≠ addrs.swapAggregatorId ∧
    req'.recipient ≠ addrs.swapAggregatorId))
  let staticFee := swapFeeAmount req'.amountOut req'.feeBps
  let refFee := if req'.referralId = 0 then 0 else swapFeeAmount req'.amountOut req'.referralFeeBps
  let payout := req'.amountOut - (staticFee + refFee)
  let res ← HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
    [StellarAsset.intValue req'.amountIn, StellarAsset.intValue req'.minOut]
    (mockSwapAggregatorBody addrs env.ctx req')
  ok ((staticFee, refFee, payout), res.2)

theorem swapAggregatorReserveExecute_unauthorized_rollback (addrs : ProtocolAddrs)
    (trader : SourceAccountAuth.Account) (env : EnvState) (req : SwapRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : trader ≠ env.state.auth.source) :
    HostBridge.runAtomic (fun e r => do
      let e1 ← HostBridge.requireAuth e (.account trader)
      swapAggregatorReserveExecute addrs e1 r) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back trader env req
    (fun r e1 => swapAggregatorReserveExecute addrs e1 r) noSigned nonempty wrong

theorem swapAggregatorReserveExecute_same_token_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hSame : req.tokenIn = req.tokenOut) :
    HostBridge.runAtomic (swapAggregatorReserveExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapAggregatorReserveExecute
  have hF : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut ∧
      req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP ∧ req.tokenIn ≠ req.tokenOut ∧
      req.venueId ≠ addrs.swapAggregatorId ∧ req.venueId ≠ req.trader ∧
      req.venueId ≠ req.recipient ∧ req.trader ≠ addrs.swapAggregatorId ∧
      req.recipient ≠ addrs.swapAggregatorId) = false := by
    simp only [decide_eq_false_iff_not]; intro h; exact h.2.2.2.2.1 hSame
  simp [hF]

theorem swapAggregatorReserveExecute_fee_cap_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest) (hOver : req.feeBps + req.referralFeeBps > SWAP_FEE_CAP) :
    HostBridge.runAtomic (swapAggregatorReserveExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapAggregatorReserveExecute
  have hF : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut ∧
      req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP ∧ req.tokenIn ≠ req.tokenOut ∧
      req.venueId ≠ addrs.swapAggregatorId ∧ req.venueId ≠ req.trader ∧
      req.venueId ≠ req.recipient ∧ req.trader ≠ addrs.swapAggregatorId ∧
      req.recipient ≠ addrs.swapAggregatorId) = false := by
    simp only [decide_eq_false_iff_not]; intro h; omega
  simp [hF]

private theorem swapReserveBody_ok_elim {addrs : ProtocolAddrs} {baseCtx : LedgerState.Context}
    {req : SwapRequest} {st0 childSt : LedgerState.State} {ret : RuntimeVal}
    (hCo : req.coMingleReserves = true)
    (hRun : (mockSwapAggregatorBody addrs baseCtx req).run st0 = (.ok ret, childSt)) :
    let staticFee := swapFeeAmount req.amountOut req.feeBps
    let refFee := if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps
    let totalFee := staticFee + refFee
    let payout := req.amountOut - totalFee
    req.tokenIn ≠ req.tokenOut ∧ 0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut ∧
    req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP ∧
    req.venueId ≠ addrs.swapAggregatorId ∧ req.venueId ≠ req.trader ∧
    req.venueId ≠ req.recipient ∧ req.trader ≠ addrs.swapAggregatorId ∧
    req.recipient ≠ addrs.swapAggregatorId ∧
    req.minOut ≤ payout ∧ 0 < payout ∧
    ∃ sAuth sPull sHopIn sHopOut sAdmin sRef sRes sPay,
      (nestedRequireAuth baseCtx (.contract req.trader)).run st0 = (.ok (), sAuth) ∧
      (nestedSacTransfer baseCtx req.tokenIn (.contract req.trader) (.contract addrs.swapAggregatorId) req.amountIn).run sAuth = (.ok (), sPull) ∧
      sacBalOf req.tokenIn sPull.store addrs.swapAggregatorId - sacBalOf req.tokenIn sAuth.store addrs.swapAggregatorId = req.amountIn ∧
      (nestedSacTransfer baseCtx req.tokenIn (.contract addrs.swapAggregatorId) (.contract req.venueId) req.amountIn).run sPull = (.ok (), sHopIn) ∧
      (nestedSacTransfer baseCtx req.tokenOut (.contract req.venueId) (.contract addrs.swapAggregatorId) req.amountOut).run sHopIn = (.ok (), sHopOut) ∧
      sacBalOf req.tokenIn sPull.store addrs.swapAggregatorId - sacBalOf req.tokenIn sHopOut.store addrs.swapAggregatorId = req.amountIn ∧
      sacBalOf req.tokenOut sHopOut.store addrs.swapAggregatorId - sacBalOf req.tokenOut sPull.store addrs.swapAggregatorId = req.amountOut ∧
      (if staticFee > 0 then nestedStorageSet baseCtx addrs.swapAggregatorId swapFeeCodec req.tokenOut (req.prevFeeAccrued + staticFee) else pure ()).run sHopOut = (.ok (), sAdmin) ∧
      (if refFee > 0 then nestedStorageSet baseCtx addrs.swapAggregatorId swapReferralFeeCodec (req.referralId, req.tokenOut) (req.prevRefFeeAccrued + refFee) else pure ()).run sAdmin = (.ok (), sRef) ∧
      (if totalFee > 0 then nestedStorageSet baseCtx addrs.swapAggregatorId swapReservedTotalCodec req.tokenOut (req.prevReservedTotal + totalFee) else pure ()).run sRef = (.ok (), sRes) ∧
      (nestedSacTransfer baseCtx req.tokenOut (.contract addrs.swapAggregatorId) (.contract req.recipient) payout).run sRes = (.ok (), sPay) ∧
      childSt = { sPay with events := Events.publish sPay.events addrs.swapAggregatorId [.symbol "swap".toUTF8] (StellarAsset.intValue payout) } := by
  unfold mockSwapAggregatorBody mockSwapAggregatorReserveBody at hRun
  rw [hCo] at hRun; simp only [↓reduceIte] at hRun
  obtain ⟨⟨⟩, sAuth, hAuth, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, _, hChkTok, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hTokNe, hChkTokEq⟩ := exceptState_requireHostCond_ok hChkTok; rw [hChkTokEq] at hRun
  obtain ⟨⟨⟩, _, hChkAmt, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hAmtC, hChkAmtEq⟩ := exceptState_requireHostCond_ok hChkAmt; rw [hChkAmtEq] at hRun
  obtain ⟨⟨⟩, _, hChkCap, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hCapC, hChkCapEq⟩ := exceptState_requireHostCond_ok hChkCap; rw [hChkCapEq] at hRun
  obtain ⟨⟨⟩, _, hChkVen, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hVenC, hChkVenEq⟩ := exceptState_requireHostCond_ok hChkVen; rw [hChkVenEq] at hRun
  obtain ⟨_, _, hG0, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hG01, hG02⟩ := exceptState_get_ok hG0; rw [hG01, hG02] at hRun
  obtain ⟨⟨⟩, sPull, hPull, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨_, _, hG1, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hG11, hG12⟩ := exceptState_get_ok hG1; rw [hG11, hG12] at hRun
  obtain ⟨⟨⟩, _, hChkCred, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hCredC, hChkCredEq⟩ := exceptState_requireHostCond_ok hChkCred; rw [hChkCredEq] at hRun
  obtain ⟨⟨⟩, sHopIn, hHopIn, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, sHopOut, hHopOut, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨_, _, hG2, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hG21, hG22⟩ := exceptState_get_ok hG2; rw [hG21, hG22] at hRun
  obtain ⟨⟨⟩, _, hChkSpent, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hSpentC, hChkSpentEq⟩ := exceptState_requireHostCond_ok hChkSpent; rw [hChkSpentEq] at hRun
  have hTokNe' := of_decide_eq_true hTokNe
  have ⟨hPosIn, hPosMin, hPosOut⟩ := of_decide_eq_true hAmtC
  have hCap := of_decide_eq_true hCapC
  have ⟨hV1, hV2, hV3, hV4, hV5⟩ := of_decide_eq_true hVenC
  have ⟨hCredEq, _⟩ := of_decide_eq_true hCredC
  have ⟨hSpentEq, _⟩ := of_decide_eq_true hSpentC
  have hHopOutEff := (nestedSacTransfer_balance_effect hHopOut).2.2 hV1
  have hHopInOutPres := nestedSacTransfer_preserves_other_token hTokNe'.symm hHopIn addrs.swapAggregatorId
  have hRecEq : sacBalOf req.tokenOut sHopOut.store addrs.swapAggregatorId -
      sacBalOf req.tokenOut sPull.store addrs.swapAggregatorId = req.amountOut := by
    rw [hHopOutEff.2.1, hHopInOutPres]; omega
  rw [hRecEq] at hRun
  obtain ⟨⟨⟩, sAdmin, hAdmin, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, sRef, hRef, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, sRes, hRes, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, _, hChkSlip, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨hSlipC, hChkSlipEq⟩ := exceptState_requireHostCond_ok hChkSlip; rw [hChkSlipEq] at hRun
  have ⟨hSlip, hPayPos⟩ := of_decide_eq_true hSlipC
  obtain ⟨⟨⟩, sPay, hPay, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, sEv, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hSEv : { sPay with events := (Events.publish sPay.events addrs.swapAggregatorId [.symbol "swap".toUTF8]
      (StellarAsset.intValue (req.amountOut - (swapFeeAmount req.amountOut req.feeBps +
        (if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps))))) } = sEv := (Prod.mk.inj hEv).2
  have hCh : sEv = childSt := (Prod.mk.inj hPure).2; subst hCh; subst hSEv
  exact ⟨hTokNe', hPosIn, hPosMin, hPosOut, hCap, hV1, hV2, hV3, hV4, hV5, hSlip, hPayPos,
    sAuth, sPull, sHopIn, sHopOut, sAdmin, sRef, sRes, sPay,
    hAuth, hPull, hCredEq, hHopIn, hHopOut, hSpentEq, hRecEq, hAdmin, hRef, hRes, hPay, rfl⟩

theorem swapAggregatorReserveExecute_slippage_rollback (addrs : ProtocolAddrs) (env : EnvState)
    (req : SwapRequest)
    (hSlip : req.amountOut - (swapFeeAmount req.amountOut req.feeBps +
      if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) < req.minOut) :
    HostBridge.runAtomic (swapAggregatorReserveExecute addrs) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold swapAggregatorReserveExecute
  apply okOrPanic_bind_fail_panic (okOrPanic_requireCond _); intro _
  have hInvFail : HostBridge.invokeContract env addrs.swapAggregatorId "execute_strategy"
      [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]
      (mockSwapAggregatorBody addrs env.ctx { req with coMingleReserves := true }) = .fail .panic := by
    unfold HostBridge.invokeContract HostBridge.liftHost LedgerState.call; dsimp only
    cases hRe : LedgerState.checkReentry .prohibited env.state.activeFrames addrs.swapAggregatorId with
    | error => simp [Except.map]
    | ok u =>
      cases u; dsimp only
      cases hRun : (mockSwapAggregatorBody addrs env.ctx { req with coMingleReserves := true }).run
          (LedgerState.pushAuthFrame ⟨addrs.swapAggregatorId, "execute_strategy",
            [StellarAsset.intValue req.amountIn, StellarAsset.intValue req.minOut]⟩ env.state) with
      | mk res childSt =>
        cases res with
        | error => simp [Except.map]
        | ok _ =>
          exfalso
          obtain ⟨_, _, _, _, _, _, _, _, _, _, hMinLe, _⟩ := swapReserveBody_ok_elim (req := { req with coMingleReserves := true }) rfl hRun
          dsimp only at hMinLe; omega
  simp [hInvFail]

private theorem swapCondStorageSet_preserves_sacBal {baseCtx : LedgerState.Context}
    {cid tok : Auth.ContractId} {Key Value DecodeError : Type}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {c : Prop} [Decidable c] {k : Key} {v : Value} {st next : LedgerState.State}
    (hTok : tok ≠ cid)
    (h : (if c then nestedStorageSet baseCtx cid codec k v else pure ()).run st = (.ok (), next)) :
    (∀ p, sacBalOf tok next.store p = sacBalOf tok st.store p) ∧
    (∀ slot, slot ≠ ⟨cid, .persistent, codec.encodeKey k⟩ → next.store slot = st.store slot) := by
  by_cases hc : c
  · simp only [hc, ↓reduceIte] at h
    obtain ⟨_, hSlot⟩ := nestedStorageSet_elim h
    exact ⟨fun p => sacBalOf_eq_of_slot_eq (hSlot _ fun hEq => hTok (congrArg Storage.Slot.contract hEq)), hSlot⟩
  · simp only [hc, ↓reduceIte, ExceptT.run, Pure.pure, ExceptT.pure] at h
    have hEq : st = next := (Prod.mk.inj h).2; subst hEq
    exact ⟨fun _ => rfl, fun _ _ => rfl⟩

/-- Full conservation, co-mingled reserve backing (`sacBal ≥ ReservedTotal`), measured-delta
check (`spent == amount_in`), and slot isolation for `swapAggregatorReserveExecute`. -/
theorem swapAggregatorReserve_conservation_and_bounds (addrs : ProtocolAddrs)
    (env next : EnvState) (req : SwapRequest) (staticFee refFee payout : Int) (parties : List Auth.ContractId)
    (hTokIn : TokenDisjointFromContracts addrs req.tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs req.tokenOut)
    (hNodup : parties.Nodup)
    (hTrIn : req.trader ∈ parties) (hRecIn : req.recipient ∈ parties)
    (hSwIn : addrs.swapAggregatorId ∈ parties) (hVenIn : req.venueId ∈ parties)
    (hExec : swapAggregatorReserveExecute addrs env req = ok ((staticFee, refFee, payout), next)) :
    req.tokenIn ≠ req.tokenOut ∧ 0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut ∧
    req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP ∧
    staticFee = swapFeeAmount req.amountOut req.feeBps ∧
    refFee = (if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) ∧
    0 ≤ staticFee ∧ 0 ≤ refFee ∧ staticFee + refFee ≤ req.amountOut ∧
    payout = req.amountOut - (staticFee + refFee) ∧ req.minOut ≤ payout ∧ 0 < payout ∧
    sumBalances req.tokenIn next.state.store parties = sumBalances req.tokenIn env.state.store parties ∧
    sumBalances req.tokenOut next.state.store parties = sumBalances req.tokenOut env.state.store parties ∧
    sacBalOf req.tokenIn next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenIn env.state.store addrs.swapAggregatorId ∧
    sacBalOf req.tokenOut next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenOut env.state.store addrs.swapAggregatorId + (staticFee + refFee) ∧
    (0 ≤ req.prevReservedTotal → req.prevReservedTotal ≤ sacBalOf req.tokenOut env.state.store addrs.swapAggregatorId →
      req.prevReservedTotal + (staticFee + refFee) ≤ sacBalOf req.tokenOut next.state.store addrs.swapAggregatorId) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenIn, .persistent, SacContractBalance.key owner⟩) →
      (∀ owner, slot ≠ ⟨req.tokenOut, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey req.tokenOut⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (req.referralId, req.tokenOut)⟩ →
      slot ≠ ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey req.tokenOut⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold swapAggregatorReserveExecute at hExec
  obtain ⟨⟨⟩, hCond, hExec⟩ := result_bind_ok hExec
  have ⟨hPosIn, hPosMin, hPosOut, hCap, hTokNe, hV1, hV2, hV3, hV4, hV5⟩ :=
    of_decide_eq_true (requireCond_eq_ok hCond)
  dsimp only at hPosIn hPosMin hPosOut hCap hTokNe hV1 hV2 hV3 hV4 hV5
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  obtain ⟨_, _, _, _, _, _, _, _, _, _, hSlip, hPayPos,
      sAuth, sPull, sHopIn, sHopOut, sAdmin, sRef, sRes, sPay,
      hAuth, hPull, hCredEq, hHopIn, hHopOut, hSpentEq, hRecEq, hAdmin, hRef, hRes, hPay, rfl⟩ :=
    swapReserveBody_ok_elim (req := { req with coMingleReserves := true }) rfl hRun
  have ⟨_, _, hAuthSlot⟩ := nestedRequireAuth_elim hAuth
  have hAuthBal : ∀ tok p, sacBalOf tok sAuth.store p = sacBalOf tok env.state.store p := fun tok p =>
    sacBalOf_eq_of_slot_eq (hAuthSlot _ (by simp))
  have ⟨hAdminBalIn, hAdminSlot⟩ := swapCondStorageSet_preserves_sacBal hTokIn.2.2.1 hAdmin
  have ⟨hAdminBalOut, _⟩ := swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hAdmin
  have ⟨hRefBalIn, hRefSlot⟩ := swapCondStorageSet_preserves_sacBal hTokIn.2.2.1 hRef
  have ⟨hRefBalOut, _⟩ := swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRef
  have ⟨hResBalIn, hResSlot⟩ := swapCondStorageSet_preserves_sacBal hTokIn.2.2.1 hRes
  have ⟨hResBalOut, _⟩ := swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRes
  have hStaticB := swapFeeAmount_bounds (amountIn := req.amountOut) (feeBps := req.feeBps) (by omega) (by omega)
  have hRefB : 0 ≤ (if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) ∧
      (if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) ≤ req.amountOut := by
    split
    · exact ⟨le_refl 0, by omega⟩
    · exact swapFeeAmount_bounds (amountIn := req.amountOut) (feeBps := req.referralFeeBps) (by omega) (by omega)
  have hFeeSum : swapFeeAmount req.amountOut req.feeBps +
      (if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) ≤ req.amountOut := by
    unfold swapFeeAmount BPS at *
    by_cases hR0 : req.referralId = 0
    · simp [hR0]; exact hStaticB.2
    · simp only [hR0, ↓reduceIte]
      have h1 : req.amountOut * (req.feeBps : Int) + req.amountOut * (req.referralFeeBps : Int) =
          req.amountOut * ((req.feeBps + req.referralFeeBps : Nat) : Int) := by push_cast; ring
      have hProdLe : req.amountOut * ((req.feeBps + req.referralFeeBps : Nat) : Int) ≤ req.amountOut * 10000 :=
        Int.mul_le_mul_of_nonneg_left (by unfold SWAP_FEE_CAP at hCap; omega) (by omega)
      have hDiv := Int.ediv_le_ediv (by decide : (0 : Int) < 10000) hProdLe
      have hSimp : req.amountOut * 10000 / 10000 = req.amountOut := Int.mul_ediv_cancel req.amountOut (by decide)
      set a := req.amountOut * (req.feeBps : Int)
      set b := req.amountOut * (req.referralFeeBps : Int)
      have ha : 10000 * (a / 10000) ≤ a := by
        have := Int.mul_ediv_add_emod a 10000; have := Int.emod_nonneg a (by decide : (10000 : Int) ≠ 0); omega
      have hb : 10000 * (b / 10000) ≤ b := by
        have := Int.mul_ediv_add_emod b 10000; have := Int.emod_nonneg b (by decide : (10000 : Int) ≠ 0); omega
      have hSumDiv : a / 10000 + b / 10000 ≤ (a + b) / 10000 := by
        have hMul : 10000 * (a / 10000 + b / 10000) ≤ a + b := by omega
        have := Int.ediv_le_ediv (by decide : (0 : Int) < 10000) hMul
        have hC : 10000 * (a / 10000 + b / 10000) / 10000 = a / 10000 + b / 10000 :=
          Int.mul_ediv_cancel_left _ (by decide)
        omega
      omega
  have hSumIn : sumBalances req.tokenIn sPay.store parties = sumBalances req.tokenIn env.state.store parties := by
    rw [sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hTokNe hPay p,
      sumBalances_congr fun p _ => hResBalIn p, sumBalances_congr fun p _ => hRefBalIn p,
      sumBalances_congr fun p _ => hAdminBalIn p,
      sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hTokNe hHopOut p,
      nestedSacTransfer_conserves_sum hNodup hSwIn hVenIn hHopIn,
      nestedSacTransfer_conserves_sum hNodup hTrIn hSwIn hPull]
    exact sumBalances_congr fun p _ => hAuthBal req.tokenIn p
  have hSumOut : sumBalances req.tokenOut sPay.store parties = sumBalances req.tokenOut env.state.store parties := by
    rw [nestedSacTransfer_conserves_sum hNodup hSwIn hRecIn hPay,
      sumBalances_congr fun p _ => hResBalOut p, sumBalances_congr fun p _ => hRefBalOut p,
      sumBalances_congr fun p _ => hAdminBalOut p,
      nestedSacTransfer_conserves_sum hNodup hVenIn hSwIn hHopOut,
      sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hTokNe.symm hHopIn p,
      sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hTokNe.symm hPull p]
    exact sumBalances_congr fun p _ => hAuthBal req.tokenOut p
  have hSwInBal : sacBalOf req.tokenIn sPay.store addrs.swapAggregatorId =
      sacBalOf req.tokenIn env.state.store addrs.swapAggregatorId := by
    rw [nestedSacTransfer_preserves_other_token hTokNe hPay addrs.swapAggregatorId,
      hResBalIn, hRefBalIn, hAdminBalIn]
    have hInEff := (nestedSacTransfer_balance_effect hHopIn).2.2 hV1.symm
    have hPullEff := (nestedSacTransfer_balance_effect hPull).2.2 hV4
    rw [nestedSacTransfer_preserves_other_token hTokNe hHopOut addrs.swapAggregatorId,
      hInEff.1, hPullEff.2.1, hAuthBal req.tokenIn addrs.swapAggregatorId]; omega
  have hSwOutBal : sacBalOf req.tokenOut sPay.store addrs.swapAggregatorId =
      sacBalOf req.tokenOut env.state.store addrs.swapAggregatorId +
        (swapFeeAmount req.amountOut req.feeBps +
          if req.referralId = 0 then 0 else swapFeeAmount req.amountOut req.referralFeeBps) := by
    have hPayEff := (nestedSacTransfer_balance_effect hPay).2.2 hV5.symm
    have hOutEff := (nestedSacTransfer_balance_effect hHopOut).2.2 hV1
    rw [hPayEff.1, hResBalOut, hRefBalOut, hAdminBalOut, hOutEff.2.1,
      nestedSacTransfer_preserves_other_token hTokNe.symm hHopIn addrs.swapAggregatorId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hPull addrs.swapAggregatorId,
      hAuthBal req.tokenOut addrs.swapAggregatorId]
    dsimp only; omega
  refine ⟨hTokNe, hPosIn, hPosMin, hPosOut, hCap, rfl, rfl, hStaticB.1, hRefB.1, hFeeSum, rfl,
    hSlip, hPayPos, hSumIn, hSumOut, hSwInBal, hSwOutBal, fun _ hResLe => by
      change _ ≤ sacBalOf req.tokenOut sPay.store addrs.swapAggregatorId; rw [hSwOutBal]; omega,
    fun slot hNT hNI hNO hNA hNR hNRes => ?_⟩
  change sPay.store slot = env.state.store slot
  rw [nestedSacTransfer_preserves_non_sac_slots hPay slot hNT hNO,
    hResSlot slot hNRes, hRefSlot slot hNR, hAdminSlot slot hNA,
    nestedSacTransfer_preserves_non_sac_slots hHopOut slot hNT hNO,
    nestedSacTransfer_preserves_non_sac_slots hHopIn slot hNT hNI,
    nestedSacTransfer_preserves_non_sac_slots hPull slot hNT hNI,
    hAuthSlot slot hNT]
  rfl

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
    (∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue ctrlEvAmt, false, true⟩]) ∧
    sacBalOf colToken next.state.store addrs.poolId = sacBalOf colToken env.state.store addrs.poolId + colAmt ∧
    sacBalOf colToken next.state.store addrs.swapAggregatorId = sacBalOf colToken env.state.store addrs.swapAggregatorId := by
  unfold supplyToPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg; obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨⟨⟩, hH, hLeg⟩ := result_bind_ok hLeg; obtain ⟨e3, h3, h4⟩ := result_bind_ok hLeg
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, h2Slot, h2Tok, _⟩ := invokeWriteEmit_spec h2
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h3 h4
  refine ⟨requireCond_eq_ok hH, fun tok hNTk hNP hNC p => ?_, ?_, ?_, fun slot hNT hNCol hNP hNC => ?_, hTailEv, ?_, ?_⟩
  · rw [hTailBal tok hNC p, h2Tok tok hNP p, sacTransferOn_preserves_other_token hNTk h1 p]
  · rw [hTailBal colToken hTok.2.1 addrs.controllerId, h2Tok colToken hTok.1 addrs.controllerId, h1Eff.1]
  · rw [sumBalances_congr fun p _ => hTailBal colToken hTok.2.1 p,
      sumBalances_congr fun p _ => h2Tok colToken hTok.1 p,
      sacTransferOn_conserves_sum (addrs.fiveParties_nodup hDist) (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]) h1]
  · rw [hTailSlot slot hNC, h2Slot slot hNP, sacTransferOn_preserves_non_sac_slots h1 slot hNT hNCol]
  · rw [hTailBal colToken hTok.2.1 addrs.poolId, h2Tok colToken hTok.1 addrs.poolId, h1Eff.2.1]
  · rw [hTailBal colToken hTok.2.1 addrs.swapAggregatorId, h2Tok colToken hTok.1 addrs.swapAggregatorId,
      h1Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).2.1.2.1.symm]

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
    (∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol ctrlTopic.toUTF8], StellarAsset.intValue netRepay, false, true⟩]) ∧
    (netRepay + excess = repayAmt →
      sacBalOf debtToken next.state.store addrs.poolId = sacBalOf debtToken env.state.store addrs.poolId + netRepay) ∧
    sacBalOf debtToken next.state.store addrs.swapAggregatorId = sacBalOf debtToken env.state.store addrs.swapAggregatorId := by
  unfold repayPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg; obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e3, h3, hLeg⟩ := result_bind_ok hLeg; obtain ⟨⟨⟩, hH, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e4, h4, h5⟩ := result_bind_ok hLeg
  have hNodup5 := addrs.fiveParties_nodup hDist
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, _, _, h2Diff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 (dist_UC hDist).symm
  obtain ⟨_, hTailBal, hTailSlot, hTailEv⟩ := commitAccountEmit_spec h4 h5
  refine ⟨requireCond_eq_ok hH, fun tok hNTk hNP hNC p => ?_, ?_, ?_, fun slot hNT hNDebt hNP hNC => ?_, hTailEv, fun hSum => ?_, ?_⟩
  · rw [hTailBal tok hNC p, sacTransferOn_preserves_other_token hNTk h3 p, h2Other tok hNTk hNP p, sacTransferOn_preserves_other_token hNTk h1 p]
  · rw [hTailBal debtToken hTok.2.1 addrs.controllerId, h3Eff.1, h2Eff.2.1, h1Eff.1]; omega
  · rw [sumBalances_congr fun p _ => hTailBal debtToken hTok.2.1 p,
      sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]) h3,
      h2Sum addrs.fiveParties hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]),
      sacTransferOn_conserves_sum hNodup5 (by simp [ProtocolAddrs.fiveParties]) (by simp [ProtocolAddrs.fiveParties]) h1]
  · rw [hTailSlot slot hNC, sacTransferOn_preserves_non_sac_slots h3 slot hNT hNDebt,
      h2Slot slot hNT hNDebt hNP, sacTransferOn_preserves_non_sac_slots h1 slot hNT hNDebt]
  · rw [hTailBal debtToken hTok.2.1 addrs.poolId, h3Eff.2.2 addrs.poolId (dist_PC hDist) (dist_UP hDist).symm, h2Eff.1, h1Eff.2.1]; omega
  · rw [hTailBal debtToken hTok.2.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_CSw hDist).symm,
      h1Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).2.1.2.1.symm]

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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (multiplyFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold multiplyFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem multiplyFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest) (hSlip : req.swappedColOut < req.minColOut) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold multiplyFlow
  step_notpaused; step_auth; step_cond; step_cond; step_sac; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem multiplyFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MultiplyRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral + (req.initialCol + req.swappedColOut), debt := req.account.debt + req.debtAmount } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (multiplyFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold multiplyFlow
  step_notpaused; step_auth; step_cond; step_cond; step_sac; step_twe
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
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
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv, _, _⟩ := supplyToPoolCommitLeg_spec hDist hColTok hLeg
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
  let () ← requireNotPaused addrs env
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
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem repayWithCollateralFlow_slippage_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralRequest)
    (hSlip : req.swappedDebtOut < req.minDebtOut) :
    HostBridge.runAtomic (repayWithCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold repayWithCollateralFlow
  step_notpaused; step_auth; step_cond; step_twe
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
  step_notpaused; step_auth; step_cond; step_twe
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, dOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hColTok hDebtTok hTokNe h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv, _, _⟩ := repayPoolCommitLeg_spec hDist hDebtTok hLeg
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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (swapCollateralFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapCollateralFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem swapCollateralFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest) (hSlip : req.swappedNewColOut < req.minNewColOut) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapCollateralFlow
  step_notpaused; step_auth; step_cond; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem swapCollateralFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapCollateralRequest)
    (hUnhealthy : ({ req.account with collateral := req.account.collateral - req.fromAmount, collateralAlt := req.account.collateralAlt + req.swappedNewColOut } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapCollateralFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapCollateralFlow
  step_notpaused; step_auth; step_cond; step_twe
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, nOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hOldTok hNewTok hTokNe h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv, _, _⟩ := supplyToPoolCommitLeg_spec hDist hNewTok hLeg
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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (swapDebtFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapDebtFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem swapDebtFlow_slippage_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest) (hSlip : req.swappedOldDebtOut < req.minOldDebtOut) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapDebtFlow
  step_notpaused; step_auth; step_cond; step_cond; step_twe; rw [swapLeg_slippage_fails hSlip]; simp

theorem swapDebtFlow_unhealthy_rollback (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : SwapDebtRequest)
    (hUnhealthy : ({ req.account with debt := req.account.debt - min req.swappedOldDebtOut req.account.debt, debtAlt := req.account.debtAlt + req.newDebtAmount } : AccountPositionState).isHealthyLtv = false) :
    HostBridge.runAtomic (swapDebtFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold swapDebtFlow
  step_notpaused; step_auth; step_cond; step_cond; step_twe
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokNe, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, rOut⟩, e4⟩, h34, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSlip, rfl, hSfGe, hSfLe, h4SumIn, h4SumOut, h4CtrlIn, h4CtrlOut, h4Slot⟩ :=
    poolToCtrlThenSwap_spec hDist hNewTok hOldTok hTokNe.symm h2 h34
  obtain ⟨hH, hLegOther, hLegCtrl, hLegSum, hLegSlot, hLegEv, _, _⟩ := repayPoolCommitLeg_spec hDist hOldTok hLeg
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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (poolFlashLoanFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold poolFlashLoanFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem poolFlashLoanFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : PoolFlashLoanRequest)
    (hDisabled : req.market.isFlashloanable = false) :
    HostBridge.runAtomic (poolFlashLoanFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold poolFlashLoanFlow; step_notpaused; step_auth; simp [hDisabled]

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
  step_notpaused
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
  obtain ⟨hRawOr, hFitsRaw⟩ := SacAllowance.read_after_write hWrite hRead'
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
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
  let () ← requireNotPaused addrs env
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
    HostBridge.runAtomic (flashPositionFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem flashPositionFlow_not_flashloanable_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionRequest)
    (hDisabled : req.debtMarket.isFlashloanable = false) :
    HostBridge.runAtomic (flashPositionFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionFlow; step_notpaused; step_auth; simp [hDisabled]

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
  step_notpaused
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
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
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

/-! ### 3.8 Controller Blend Migration Strategy (`contracts/controller/src/strategies/migrate_blend.rs`) -/

def FLASH_GUARD_ACTIVE_ERR : UInt32 := 2001
def BLEND_POOL_NOT_APPROVED_ERR : UInt32 := 2002
def MIGRATE_EMPTY_REQUEST_ERR : UInt32 := 2003
def MIGRATE_INVALID_CAP_ERR : UInt32 := 2004

/-! ### Flash-loan flag (`storage/account.rs`, `risk/validation.rs`) -/

/-- The controller's `FlashLoanOngoing` slot in temporary storage. -/
abbrev flashFlagSlot (ctrl : Auth.ContractId) : Storage.Slot Auth.ContractId RuntimeVal :=
  ⟨ctrl, .temporary, flashGuardCodec.encodeKey ()⟩

theorem flashFlagSlot_ne_nonce (ctrl : Auth.ContractId) (key : AuthNonce.Key) :
    flashFlagSlot ctrl ≠ LedgerState.nonceSlot key := fun h =>
  StorageCodecs.tagged_ne_nonceKeyVal "FlashLoanOngoing" [] key (by decide)
    (congrArg Storage.Slot.key h)

/-- `is_flash_loan_ongoing` before `unwrap_or(false)`: the raw temporary read. -/
def flagGet (env : EnvState) (ctrl : Auth.ContractId) : Result (Option Bool) :=
  HostBridge.storageGet (withContractEnv env ctrl) .temporary flashGuardCodec ()

/-- `set_flash_loan_ongoing(env, true)`. -/
def flagSet (env : EnvState) (ctrl : Auth.ContractId) : Result EnvState := do
  let next ← HostBridge.storageSet (withContractEnv env ctrl) .temporary flashGuardCodec () true
  ok { env with state := next.state }

/-- `set_flash_loan_ongoing(env, false)`: removes the temporary entry. -/
def flagRemove (env : EnvState) (ctrl : Auth.ContractId) : Result EnvState := do
  let next ← HostBridge.storageRemove (withContractEnv env ctrl) .temporary flashGuardCodec ()
  ok { env with state := next.state }

/-- `require_not_flash_loaning`: rejects while the flag reads `true`. -/
def requireNotFlashLoaning (addrs : ProtocolAddrs) (env : EnvState) : Result Unit := do
  let fg ← flagGet env addrs.controllerId
  requireCond (decide (fg.getD false = false))

/-- `with_flash_guard`: sets the flag, runs `action`, and removes the flag only when it was not
already set, so an outer guard stays active. It never rejects by itself; reentry is blocked by
`requireNotFlashLoaning` at the guarded entrypoints. -/
def withFlashGuard {α : Type} (addrs : ProtocolAddrs) (env : EnvState)
    (action : EnvState → Result (α × EnvState)) : Result (α × EnvState) := do
  let prev ← flagGet env addrs.controllerId
  let e1 ← flagSet env addrs.controllerId
  let out ← action e1
  if prev.getD false then ok out
  else do
    let e3 ← flagRemove out.2 addrs.controllerId
    ok (out.1, e3)

/-- While the flag is set, every guarded entrypoint aborts at `require_not_flash_loaning`. -/
theorem requireNotFlashLoaning_blocked (addrs : ProtocolAddrs) (env : EnvState)
    (hActive : flagGet env addrs.controllerId = ok (some true)) :
    requireNotFlashLoaning addrs env = fail .panic := by
  simp [requireNotFlashLoaning, hActive]

private theorem flagSet_elim {env next : EnvState} {ctrl : Auth.ContractId}
    (h : flagSet env ctrl = ok next) :
    next.ctx = env.ctx ∧
    (∀ slot, slot ≠ flashFlagSlot ctrl → next.state.store slot = env.state.store slot) := by
  unfold flagSet at h
  obtain ⟨mid, hSet, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst hRet
  refine ⟨rfl, fun slot hNe => ?_⟩
  exact HostBridge.storageSet_preserves_other_slots hSet slot (by
    simpa [withContractEnv, withContractCtx, Storage.Context.slot] using hNe)

private theorem flagRemove_elim {env next : EnvState} {ctrl : Auth.ContractId}
    (h : flagRemove env ctrl = ok next) :
    next.ctx = env.ctx ∧ next.state.store (flashFlagSlot ctrl) = none ∧
    (∀ slot, slot ≠ flashFlagSlot ctrl → next.state.store slot = env.state.store slot) := by
  unfold flagRemove at h
  obtain ⟨mid, hRem, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst hRet
  refine ⟨rfl, ?_, fun slot hNe => ?_⟩
  · simpa [withContractEnv, withContractCtx, Storage.Context.slot] using
      HostBridge.storageRemove_clears_slot hRem
  · exact HostBridge.storageRemove_preserves_other_slots hRem slot (by
      simpa [withContractEnv, withContractCtx, Storage.Context.slot] using hNe)

private theorem flagGet_congr {env1 env2 : EnvState} {ctrl : Auth.ContractId}
    (hCtx : env2.ctx = env1.ctx)
    (hSlot : env2.state.store (flashFlagSlot ctrl) = env1.state.store (flashFlagSlot ctrl)) :
    flagGet env2 ctrl = flagGet env1 ctrl := by
  unfold flagGet
  apply HostBridge.storageGet_congr_slot
  · simp [withContractEnv, hCtx]
  · simpa [withContractEnv, withContractCtx, Storage.Context.slot] using hSlot

private theorem withFlashGuard_ok_elim {α : Type} {addrs : ProtocolAddrs} {env next : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hGuard : withFlashGuard addrs env action = ok (res, next)) :
    ∃ prev e1 e2,
      flagGet env addrs.controllerId = ok prev ∧
      flagSet env addrs.controllerId = ok e1 ∧
      action e1 = ok (res, e2) ∧
      (prev.getD false = true → next = e2) ∧
      (prev.getD false = false → flagRemove e2 addrs.controllerId = ok next) := by
  unfold withFlashGuard at hGuard
  obtain ⟨prev, hGet, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨e1, hSet, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨⟨r, e2⟩, hAct, hGuard⟩ := result_bind_ok hGuard
  by_cases hP : prev.getD false = true
  · rw [if_pos hP] at hGuard
    simp only [ok.injEq, Prod.mk.injEq] at hGuard
    obtain ⟨rfl, rfl⟩ := hGuard
    exact ⟨prev, e1, e2, hGet, hSet, hAct, fun _ => rfl, fun h => by rw [h] at hP; cases hP⟩
  · rw [ite_cond_eq_false _ _ (eq_false hP)] at hGuard
    obtain ⟨e3, hRem, hRet⟩ := result_bind_ok hGuard
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨rfl, rfl⟩ := hRet
    exact ⟨prev, e1, e2, hGet, hSet, hAct, fun h => absurd h hP, fun _ => hRem⟩

/-- A nested guard (flag already `true`) leaves the flag in place: the call is `flagSet` followed
by `action`, with no removal. -/
theorem withFlashGuard_nested_keeps_flag {α : Type} {addrs : ProtocolAddrs} {env next : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hActive : flagGet env addrs.controllerId = ok (some true))
    (hGuard : withFlashGuard addrs env action = ok (res, next)) :
    ∃ e1, flagSet env addrs.controllerId = ok e1 ∧ action e1 = ok (res, next) := by
  obtain ⟨prev, e1, e2, hGet, hSet, hAct, hOn, _⟩ := withFlashGuard_ok_elim hGuard
  rw [hActive, ok.injEq] at hGet; subst hGet
  exact ⟨e1, hSet, by rw [hAct, hOn rfl]⟩

/-- Frame of a successful guarded call: outside the flag slot, entry and `flagSet` agree, and
the exit agrees with the state `action` returned. -/
private theorem withFlashGuard_frame {α : Type} {addrs : ProtocolAddrs} {env next : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hGuard : withFlashGuard addrs env action = ok (res, next)) :
    ∃ e1 e2, action e1 = ok (res, e2) ∧ e1.ctx = env.ctx ∧
      (∀ slot, slot ≠ flashFlagSlot addrs.controllerId → e1.state.store slot = env.state.store slot) ∧
      next.ctx = e2.ctx ∧
      (∀ slot, slot ≠ flashFlagSlot addrs.controllerId → next.state.store slot = e2.state.store slot) := by
  obtain ⟨prev, e1, e2, _, hSet, hAct, hOn, hOff⟩ := withFlashGuard_ok_elim hGuard
  obtain ⟨hC1, hF1⟩ := flagSet_elim hSet
  refine ⟨e1, e2, hAct, hC1, hF1, ?_⟩
  cases hP : prev.getD false
  · obtain ⟨hC, _, hF⟩ := flagRemove_elim (hOff hP); exact ⟨hC, hF⟩
  · rw [hOn hP]; exact ⟨rfl, fun _ _ => rfl⟩

theorem requireNotFlashLoaning_congr {addrs : ProtocolAddrs} {env1 env2 : EnvState}
    (hCtx : env2.ctx = env1.ctx)
    (hSlot : env2.state.store (flashFlagSlot addrs.controllerId) =
      env1.state.store (flashFlagSlot addrs.controllerId)) :
    requireNotFlashLoaning addrs env2 = requireNotFlashLoaning addrs env1 := by
  unfold requireNotFlashLoaning; rw [flagGet_congr hCtx hSlot]

private theorem okOrPanic_flagGet (env : EnvState) (ctrl : Auth.ContractId) :
    OkOrPanic (flagGet env ctrl) := by
  dsimp only [flagGet, HostBridge.storageGet]; split <;> [exact Or.inl ⟨_, rfl⟩; exact Or.inr rfl]

private theorem okOrPanic_requireNotFlashLoaning (addrs : ProtocolAddrs) (env : EnvState) :
    OkOrPanic (requireNotFlashLoaning addrs env) :=
  okOrPanic_bind (okOrPanic_flagGet _ _) (fun _ => okOrPanic_requireCond _)

local macro "step_noflash" : tactic =>
  `(tactic| refine okOrPanic_bind_fail_panic (okOrPanic_requireNotFlashLoaning _ _) (fun _ => ?_))

/-- When the flag is off on entry, a successful guarded call leaves it cleared. -/
theorem withFlashGuard_clears_flag {α : Type} {addrs : ProtocolAddrs} {env next : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hOff : requireNotFlashLoaning addrs env = ok ())
    (hGuard : withFlashGuard addrs env action = ok (res, next)) :
    next.state.store (flashFlagSlot addrs.controllerId) = none := by
  obtain ⟨prev, _, e2, hGet, _, _, _, hRem⟩ := withFlashGuard_ok_elim hGuard
  unfold requireNotFlashLoaning at hOff
  rw [hGet, bind_ok] at hOff
  have hP : prev.getD false = false := of_decide_eq_true (requireCond_eq_ok hOff)
  exact (flagRemove_elim (hRem hP)).2.1

private theorem withFlashGuard_ok {α : Type} {addrs : ProtocolAddrs} {env e1 e2 e3 : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hGet : flagGet env addrs.controllerId = ok none)
    (hSet : flagSet env addrs.controllerId = ok e1)
    (hAct : action e1 = ok (res, e2))
    (hRem : flagRemove e2 addrs.controllerId = ok e3) :
    withFlashGuard addrs env action = ok (res, e3) := by
  unfold withFlashGuard
  simp only [hGet, hSet, hAct, bind_ok, Option.getD_none, Bool.false_eq_true, ↓reduceIte, hRem]

/-! Temporary-slot frames for the cross-contract steps around the guard. The soroban-lean frames
cover non-temporary slots only; these follow from its non-nonce SAC transfer frame. -/

private theorem nestedSacTransfer_preserves_non_nonce {baseCtx : LedgerState.Context}
    {tokenId : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {st nextSt : LedgerState.State}
    (h : (nestedSacTransfer baseCtx tokenId sender dest amt).run st = (.ok (), nextSt))
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (hOut : slot.contract ≠ tokenId)
    (hNN : ∀ key, slot ≠ LedgerState.nonceSlot key) :
    nextSt.store slot = st.store slot := by
  obtain ⟨childSt, hT, _, hSt, _⟩ := nestedSacTransfer_elim h
  rw [hSt]
  have hFr := StellarAsset.transfer_preserves_non_nonce_slots hT slot (fun owner hEq => hOut (by
    have hc := congrArg Storage.Slot.contract hEq
    simpa [withContractCtx, Storage.Context.slot] using hc)) hNN
  simpa [LedgerState.pushAuthFrame] using hFr

private theorem sacTransferOn_preserves_non_nonce {env next : EnvState} {tokenId : Auth.ContractId}
    {sender dest : StellarAsset.Address} {amt : Int}
    (h : sacTransferOn env tokenId sender dest amt = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (hOut : slot.contract ≠ tokenId)
    (hNN : ∀ key, slot ≠ LedgerState.nonceSlot key) :
    next.state.store slot = env.state.store slot := by
  obtain ⟨_, childSt, hT, _, hSt, _⟩ := sacTransferOn_elim h
  rw [hSt]
  have hFr := StellarAsset.transfer_preserves_non_nonce_slots hT slot (fun owner hEq => hOut (by
    have hc := congrArg Storage.Slot.contract hEq
    simpa [withContractCtx, Storage.Context.slot] using hc)) hNN
  simpa [LedgerState.pushAuthFrame] using hFr

private theorem invokeTransferWriteEmit_preserves_non_nonce {Key Value DecodeError : Type}
    {env next : EnvState} {calleeId : Auth.ContractId} {func : String} {args : List RuntimeVal}
    {tokenId : Auth.ContractId} {sender dest : StellarAsset.Address} {amt : Int}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {value : Value} {topic : String} {evData : RuntimeVal}
    (h : invokeTransferWriteEmit env calleeId func args tokenId sender dest amt
      codec key value topic evData = ok next)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (hOutTok : slot.contract ≠ tokenId)
    (hOutCallee : slot.contract ≠ calleeId) (hNN : ∀ key, slot ≠ LedgerState.nonceSlot key) :
    next.ctx = env.ctx ∧ next.state.store slot = env.state.store slot := by
  unfold invokeTransferWriteEmit at h
  obtain ⟨⟨_, mid⟩, hInv, hRet⟩ := result_bind_ok h
  simp only [ok.injEq] at hRet; subst next
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  obtain ⟨⟨⟩, s1, hTr, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s2, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, s3, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hS3 : { s2 with events := Events.publish s2.events calleeId [.symbol topic.toUTF8] evData } = s3 :=
    (Prod.mk.inj hEv).2
  have hCh : s3 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hS3
  refine ⟨rfl, ?_⟩
  change s2.store slot = _
  rw [(nestedStorageSet_elim hSet).2 slot (fun hEq => hOutCallee (congrArg Storage.Slot.contract hEq))]
  exact nestedSacTransfer_preserves_non_nonce hTr slot hOutTok hNN

private theorem bind_ok_pair {α β δ : Type} (x : α) (y : β) (f : α → β → Result δ) :
    (do let (a, b) ← ok (x, y); f a b) = f x y := by
  rw [bind_ok]; rfl

private theorem bind_ok_pair2 {α β γ δ : Type} (x : α) (y : β) (z : γ) (f : α → β → γ → Result δ) :
    (do let ((a, b), c) ← ok ((x, y), z); f a b c) = f x y z := by
  rw [bind_ok]; rfl

private theorem bind_ok_triple {α β γ δ : Type} (x : α) (y : β) (z : γ) (f : α → β → γ → Result δ) :
    (do let (a, b, c) ← ok (x, y, z); f a b c) = f x y z := by
  rw [bind_ok]; rfl

structure BlendDebtLeg where
  tokenId : Auth.ContractId
  cap : Int
  repayActual : Int
  market : PoolMarketState
  deriving DecidableEq, Repr

structure BlendWithdrawLeg where
  tokenId : Auth.ContractId
  minDeposit : Int
  sweptAmount : Int
  market : PoolMarketState
  deriving DecidableEq, Repr

structure MigrateBlendRequest where
  accountId : Nat
  hubId : Nat
  blendPoolId : Auth.ContractId
  debtLegs : List BlendDebtLeg
  withdrawLegs : List BlendWithdrawLeg
  account : AccountPositionState
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat

/-- Single Blend debt migration leg (`execute_migration_debt_leg` + `reconcile_debt_refunds`).
Borrows `leg.cap`, grants exact cap to `blendPoolId`, runs `withFlashGuard` `submit_repay` for
`leg.repayActual ≤ leg.cap`, and refunds strictly the measured delta `after - before` to Pool. -/
def migrateDebtLegStep (addrs : ProtocolAddrs) (blendPoolId : Auth.ContractId) (hubId : Nat)
    (env : EnvState) (leg : BlendDebtLeg) : Result (PoolMarketState × EnvState) := do
  let () ← requireCond (decide (0 < leg.cap ∧ 0 ≤ leg.repayActual ∧ leg.repayActual ≤ leg.cap ∧
    leg.cap ≤ leg.market.cash ∧ blendPoolId ≠ addrs.poolId ∧ blendPoolId ≠ addrs.controllerId))
  let beforeDebt := sacBalOf leg.tokenId env.state.store addrs.controllerId
  let m1 : PoolMarketState :=
    { leg.market with cash := leg.market.cash - leg.cap, totalBorrowed := leg.market.totalBorrowed + leg.cap }
  let e2 ← invokeTransferWriteEmit env addrs.poolId "pool_borrow" [StellarAsset.intValue leg.cap]
    leg.tokenId (.contract addrs.poolId) (.contract addrs.controllerId) leg.cap
    poolMarketCodec ⟨hubId, leg.tokenId⟩ m1 "pool_migrate_borrow" (StellarAsset.intValue leg.cap)
  let ((), eAfterSubmit) ← withFlashGuard addrs e2 fun eGuard => do
    let eGrant ← addInvokerTransferGrant eGuard leg.tokenId (.contract addrs.controllerId) (.contract blendPoolId) leg.cap
    let res ← HostBridge.invokeContract eGrant blendPoolId "submit_repay" [StellarAsset.intValue leg.cap]
      (do nestedSacTransfer eGrant.ctx leg.tokenId (.contract addrs.controllerId) (.contract blendPoolId) leg.repayActual; pure .void)
    ok ((), res.2)
  let afterDebt := sacBalOf leg.tokenId eAfterSubmit.state.store addrs.controllerId
  let refund := afterDebt - beforeDebt
  let () ← requireCond (decide (0 ≤ refund ∧ refund ≤ leg.cap))
  if refund > 0 then
    let m2 : PoolMarketState := { m1 with cash := m1.cash + refund, totalBorrowed := m1.totalBorrowed - refund }
    let e3 ← sacTransferOn eAfterSubmit leg.tokenId (.contract addrs.controllerId) (.contract addrs.poolId) refund
    let e4 ← invokeWriteEmit e3 addrs.poolId "pool_repay" [StellarAsset.intValue refund]
      poolMarketCodec ⟨hubId, leg.tokenId⟩ m2 "pool_migrate_refund" (StellarAsset.intValue refund)
    ok (m2, e4)
  else
    ok (m1, eAfterSubmit)

/-- Single Blend collateral sweep leg (`deposit_withdrawn`). Runs `withFlashGuard` `submit_withdraw`
from `blendPoolId` to `controllerId`, measures strictly `deposited = after - before`, and supplies
strictly `deposited` to Pool. -/
def migrateWithdrawLegStep (addrs : ProtocolAddrs) (blendPoolId : Auth.ContractId) (hubId : Nat)
    (env : EnvState) (leg : BlendWithdrawLeg) : Result (PoolMarketState × EnvState) := do
  let () ← requireCond (decide (0 < leg.sweptAmount ∧ leg.minDeposit ≤ leg.sweptAmount ∧
    blendPoolId ≠ addrs.poolId ∧ blendPoolId ≠ addrs.controllerId))
  let beforeWithdraw := sacBalOf leg.tokenId env.state.store addrs.controllerId
  let ((), eAfterSweep) ← withFlashGuard addrs env fun eGuard => do
    let res ← HostBridge.invokeContract eGuard blendPoolId "submit_withdraw" []
      (do nestedSacTransfer eGuard.ctx leg.tokenId (.contract blendPoolId) (.contract addrs.controllerId) leg.sweptAmount; pure .void)
    ok ((), res.2)
  let afterWithdraw := sacBalOf leg.tokenId eAfterSweep.state.store addrs.controllerId
  let deposited := afterWithdraw - beforeWithdraw
  let () ← requireCond (decide (leg.minDeposit ≤ deposited ∧ 0 < deposited))
  let e3 ← sacTransferOn eAfterSweep leg.tokenId (.contract addrs.controllerId) (.contract addrs.poolId) deposited
  let mOut : PoolMarketState :=
    { leg.market with cash := leg.market.cash + deposited, totalSupplied := leg.market.totalSupplied + deposited }
  let e4 ← invokeWriteEmit e3 addrs.poolId "pool_supply" [StellarAsset.intValue deposited]
    poolMarketCodec ⟨hubId, leg.tokenId⟩ mOut "pool_migrate_supply" (StellarAsset.intValue deposited)
  ok (mOut, e4)

def migrateDebtLegs (addrs : ProtocolAddrs) (blendPoolId : Auth.ContractId) (hubId : Nat) :
    EnvState → List BlendDebtLeg → Result (List PoolMarketState × EnvState)
  | env, [] => ok ([], env)
  | env, leg :: rest => do
    let stepRes ← migrateDebtLegStep addrs blendPoolId hubId env leg
    let restRes ← migrateDebtLegs addrs blendPoolId hubId stepRes.2 rest
    ok (stepRes.1 :: restRes.1, restRes.2)

def migrateWithdrawLegs (addrs : ProtocolAddrs) (blendPoolId : Auth.ContractId) (hubId : Nat) :
    EnvState → List BlendWithdrawLeg → Result (List PoolMarketState × EnvState)
  | env, [] => ok ([], env)
  | env, leg :: rest => do
    let stepRes ← migrateWithdrawLegStep addrs blendPoolId hubId env leg
    let restRes ← migrateWithdrawLegs addrs blendPoolId hubId stepRes.2 rest
    ok (stepRes.1 :: restRes.1, restRes.2)

/-- Full Controller `migrate_blend` flow (`contracts/controller/src/strategies/migrate_blend.rs`):
requires caller auth and no active flash loan (`require_authorized_caller`), non-empty request, allowlisted `blendPoolId`, unique debt assets,
positive debt caps, debt-leg execution + refund reconciliation, withdraw-leg sweep + supply,
WAD USD solvency finalization, and `"migrate_blend"` event emission. -/
def migrateBlendFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MigrateBlendRequest) :
    Result ((AccountPositionState × List PoolMarketState × List PoolMarketState) × EnvState) := do
  let () ← requireNotPaused addrs env
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireNotFlashLoaning addrs e1
  let () ← requireCond (decide ((req.debtLegs ≠ [] ∨ req.withdrawLegs ≠ []) ∧
    (req.debtLegs.map (·.tokenId)).Nodup ∧
    req.debtLegs.all (fun d => decide (0 < d.cap)) ∧
    req.blendPoolId ≠ addrs.poolId ∧ req.blendPoolId ≠ addrs.controllerId ∧
    0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  let appOpt ← storageGetOn e1 addrs.controllerId blendPoolApprovedCodec req.blendPoolId
  let () ← requireCond (appOpt.getD false)
  let (debtMkts, e2) ← migrateDebtLegs addrs req.blendPoolId req.hubId e1 req.debtLegs
  let (colMkts, e3) ← migrateWithdrawLegs addrs req.blendPoolId req.hubId e2 req.withdrawLegs
  let addedDebt := (req.debtLegs.map (·.repayActual)).sum
  let addedCol := (req.withdrawLegs.map (·.sweptAmount)).sum
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + addedCol, debt := req.account.debt + addedDebt }
  let () ← requireCond (isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  let e4 ← storageSetOn e3 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e5 ← emitEventOn e4 addrs.controllerId [.symbol "migrate_blend".toUTF8] (StellarAsset.intValue addedCol)
  ok ((nextAccount, debtMkts, colMkts), e5)

theorem migrateBlendFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : MigrateBlendRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (migrateBlendFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem migrateBlendFlow_empty_request_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (hDebtEmpty : req.debtLegs = []) (hWithdrawEmpty : req.withdrawLegs = []) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  step_notpaused; step_auth; step_noflash
  simp [hDebtEmpty, hWithdrawEmpty]

theorem migrateBlendFlow_nonpos_cap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (leg : BlendDebtLeg) (hMem : leg ∈ req.debtLegs) (hNonPos : leg.cap ≤ 0) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  step_notpaused; step_auth; step_noflash
  have hEx : decide (∀ x ∈ req.debtLegs, 0 < x.cap) = false := by
    simp only [decide_eq_false_iff_not, not_forall]; exact ⟨leg, hMem, by omega⟩
  simp [hEx]

theorem migrateBlendFlow_unapproved_pool_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (hNotApp : env.state.store ⟨addrs.controllerId, .persistent, blendPoolApprovedCodec.encodeKey req.blendPoolId⟩ = none) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  step_notpaused
  rcases okOrPanic_requireAuth env caller with ⟨e1, h1⟩ | h1
  · rw [h1, bind_ok]; step_noflash; step_cond
    rcases okOrPanic_storageGetOn e1 addrs.controllerId blendPoolApprovedCodec req.blendPoolId with ⟨opt, hGet⟩ | hGet
    · rw [hGet, bind_ok]
      have h1NT : e1.state.store ⟨addrs.controllerId, .persistent, blendPoolApprovedCodec.encodeKey req.blendPoolId⟩ = none := by
        rwa [HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]
      simp [storageGetOn_eq_none_of_slot_none h1NT hGet]
    · simp [hGet]
  · simp [h1]

private theorem migrateDebtLegStep_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendDebtLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (hTokNeBlend : leg.tokenId ≠ blendPoolId)
    (hStep : migrateDebtLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.cap ∧ 0 ≤ leg.repayActual ∧ leg.repayActual ≤ leg.cap ∧ leg.cap ≤ leg.market.cash ∧
    mOut = { leg.market with cash := leg.market.cash - leg.repayActual, totalBorrowed := leg.market.totalBorrowed + leg.repayActual } ∧
    (requireNotFlashLoaning addrs env = ok () → next.state.store (flashFlagSlot addrs.controllerId) = none) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) ∧
    sacBalOf leg.tokenId next.state.store addrs.poolId = sacBalOf leg.tokenId env.state.store addrs.poolId - leg.repayActual ∧
    (∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok next.state.store addrs.poolId = sacBalOf tok env.state.store addrs.poolId) ∧
    (blendPoolId ≠ addrs.swapAggregatorId → ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  unfold migrateDebtLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hCapPos, hRepNonneg, hRepLe, hCapCash, hBlPool, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, _, hStep⟩ := result_bind_ok hStep
  have hPoolNeCtrl := dist_PC hDist
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  obtain ⟨_, _, _, h2Eff, h2Sum, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨eG1, eG2, hGAct, _, hG1Fr, _, hGPFr⟩ := withFlashGuard_frame hGuard
  have hGClear : requireNotFlashLoaning addrs e2 = ok () →
      eAfter.state.store (flashFlagSlot addrs.controllerId) = none :=
    fun hOff => withFlashGuard_clears_flag hOff hGuard
  have hOffEntry : requireNotFlashLoaning addrs env = ok () → requireNotFlashLoaning addrs e2 = ok () := fun h => by
    obtain ⟨hc, hs⟩ := invokeTransferWriteEmit_preserves_non_nonce h2 (flashFlagSlot addrs.controllerId)
      (fun h => hTok.2.1 h.symm) (fun h => hPoolNeCtrl h.symm) (flashFlagSlot_ne_nonce _)
    rwa [requireNotFlashLoaning_congr hc hs]
  obtain ⟨eGrant, hGrant, hAct2⟩ := result_bind_ok hGAct; obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hAct2
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨_, hGrantStore, _⟩ := addInvokerTransferGrant_ok hGrant
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl.symm
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok eG1.state.store p = sacBalOf tok e2.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hG1Fr _ (by simp [flashFlagSlot]))
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hGPFr _ (by simp [flashFlagSlot]))
  have hSubCtrlDebt : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.cap - leg.repayActual := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.1, show sacBalOf leg.tokenId eGrant.state.store addrs.controllerId =
        sacBalOf leg.tokenId eG1.state.store addrs.controllerId by simp [sacBalOf, hGrantStore],
      hCtrlG1 leg.tokenId hTok addrs.controllerId, (h2Eff hPoolNeCtrl).2.1]
  have hAfterPoolDebt : sacBalOf leg.tokenId eAfter.state.store addrs.poolId =
      sacBalOf leg.tokenId env.state.store addrs.poolId - leg.cap := by
    rw [hCtrlAfter leg.tokenId hTok addrs.poolId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.2 addrs.poolId hPoolNeCtrl hBlPool.symm,
      show sacBalOf leg.tokenId eGrant.state.store addrs.poolId = sacBalOf leg.tokenId eG1.state.store addrs.poolId by simp [sacBalOf, hGrantStore],
      hCtrlG1 leg.tokenId hTok addrs.poolId, (h2Eff hPoolNeCtrl).1]
  have hAfterOther : ∀ tok p, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store p = sacBalOf tok env.state.store p := fun tok p hT hNe => by
    rw [hCtrlAfter tok hT p, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr p]; dsimp only [LedgerState.pushAuthFrame]
    rw [show sacBalOf tok eGrant.state.store p = sacBalOf tok eG1.state.store p by simp [sacBalOf, hGrantStore],
      hCtrlG1 tok hT p, h2Other tok hNe hT.1 p]
  have hAfterSw : blendPoolId ≠ addrs.swapAggregatorId → ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok eAfter.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId := fun hBlNeSw tok hT => by
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [hCtrlAfter leg.tokenId hTok addrs.swapAggregatorId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
      rw [hSubEff.2.2 addrs.swapAggregatorId hSwNeCtrl hBlNeSw.symm,
        show sacBalOf leg.tokenId eGrant.state.store addrs.swapAggregatorId = sacBalOf leg.tokenId eG1.state.store addrs.swapAggregatorId by simp [sacBalOf, hGrantStore],
        hCtrlG1 leg.tokenId hTok addrs.swapAggregatorId, (h2Eff hPoolNeCtrl).2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl]
    · exact hAfterOther tok addrs.swapAggregatorId hT hEq
  have hAfterAcct : ∀ aid, eAfter.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ := fun aid => by
    have hRemNe : (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        flashFlagSlot addrs.controllerId := fun h => by simp [flashFlagSlot] at h
    rw [hGPFr _ hRemNe, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_non_sac_slots hSubTr _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)]
    dsimp only [LedgerState.pushAuthFrame]
    rw [show eGrant.state.store _ = eG1.state.store _ by rw [hGrantStore], hG1Fr _ hRemNe]
    exact h2Slot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm) (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h))
  have hSumAfter : ∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok eAfter.state.store parties = sumBalances tok env.state.store parties := fun tok parties hT _ hNodup hP hC hB => by
    by_cases hEq : tok = leg.tokenId
    · subst hEq
      have hSubSum : sumBalances leg.tokenId res.2.state.store parties = sumBalances leg.tokenId eG1.state.store parties := by
        rw [hSubSt]; simpa [LedgerState.pushAuthFrame, LedgerState.popAuthFrame, hGrantStore] using nestedSacTransfer_conserves_sum hNodup hC hB hSubTr
      rw [sumBalances_congr fun p _ => hCtrlAfter leg.tokenId hTok p, hSubSum,
        sumBalances_congr fun p _ => hCtrlG1 leg.tokenId hTok p, h2Sum parties hNodup hP hC]
    · exact sumBalances_congr fun p _ => hAfterOther tok p hT hEq
  by_cases hRefPos : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId - sacBalOf leg.tokenId env.state.store addrs.controllerId > 0
  · simp only [hRefPos, ↓reduceIte] at hStep
    obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep; obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
    have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
    obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
    refine ⟨hCapPos, hRepNonneg, hRepLe, hCapCash, by rw [hSubCtrlDebt]; congr 1 <;> omega, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · intro hOff
      rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
        sacTransferOn_preserves_non_nonce h3 _ (fun h => hTok.2.1 h.symm) (flashFlagSlot_ne_nonce _)]
      exact hGClear (hOffEntry hOff)
    · intro tok hT; rw [h4Tok tok hT.1 addrs.controllerId]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [h3Eff.1, hSubCtrlDebt]; omega
      · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, hAfterOther tok addrs.controllerId hT hEq]
    · intro tok parties hT hTBl hNodup hP hC hB; rw [sumBalances_congr fun p _ => h4Tok tok hT.1 p]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [sacTransferOn_conserves_sum hNodup hC hP h3]; exact hSumAfter leg.tokenId parties hTok hTokNeBlend hNodup hP hC hB
      · rw [sacTransferOn_preserves_other_token_sum hEq h3]; exact hSumAfter tok parties hT hTBl hNodup hP hC hB
    · rw [h4Tok leg.tokenId hTok.1 addrs.poolId, h3Eff.2.1, hAfterPoolDebt, hSubCtrlDebt]; omega
    · intro tok hT hNe; rw [h4Tok tok hT.1 addrs.poolId, sacTransferOn_preserves_other_token hNe h3 addrs.poolId]; exact hAfterOther tok addrs.poolId hT hNe
    · intro hBlNeSw tok hT; rw [h4Tok tok hT.1 addrs.swapAggregatorId]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool, hAfterSw hBlNeSw leg.tokenId hTok]
      · rw [sacTransferOn_preserves_other_token hEq h3 addrs.swapAggregatorId, hAfterSw hBlNeSw tok hT]
    · intro aid; rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
        sacTransferOn_preserves_non_sac_slots h3 _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm), hAfterAcct aid]
  · simp only [hRefPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hStep; obtain ⟨rfl, rfl⟩ := hStep
    have hFull : leg.repayActual = leg.cap := by rw [hSubCtrlDebt] at hRefPos; omega
    refine ⟨hCapPos, hRepNonneg, hRepLe, hCapCash, by congr 1 <;> omega, fun hOff => hGClear (hOffEntry hOff), ?_, hSumAfter, ?_,
      fun tok hT hNe => hAfterOther tok addrs.poolId hT hNe, hAfterSw, hAfterAcct⟩
    · intro tok hT
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [hSubCtrlDebt, hFull]; omega
      · exact hAfterOther tok addrs.controllerId hT hEq
    · rw [hAfterPoolDebt, hFull]

private theorem migrateWithdrawLegStep_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendWithdrawLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (_hTokNeBlend : leg.tokenId ≠ blendPoolId)
    (hStep : migrateWithdrawLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.sweptAmount ∧ leg.minDeposit ≤ leg.sweptAmount ∧
    mOut = { leg.market with cash := leg.market.cash + leg.sweptAmount, totalSupplied := leg.market.totalSupplied + leg.sweptAmount } ∧
    (requireNotFlashLoaning addrs env = ok () → next.state.store (flashFlagSlot addrs.controllerId) = none) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) ∧
    sacBalOf leg.tokenId next.state.store addrs.poolId = sacBalOf leg.tokenId env.state.store addrs.poolId + leg.sweptAmount ∧
    (∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok next.state.store addrs.poolId = sacBalOf tok env.state.store addrs.poolId) ∧
    (blendPoolId ≠ addrs.swapAggregatorId → ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  unfold migrateWithdrawLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hSwPos, hMinLe, hBlPool, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, _, hStep⟩ := result_bind_ok hStep
  obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep; obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨eG1, eG2, hGAct, _, hG1Fr, _, hGPFr⟩ := withFlashGuard_frame hGuard
  have hGClear : requireNotFlashLoaning addrs env = ok () →
      eAfter.state.store (flashFlagSlot addrs.controllerId) = none :=
    fun hOff => withFlashGuard_clears_flag hOff hGuard
  have hOffEntry : requireNotFlashLoaning addrs env = ok () → requireNotFlashLoaning addrs env = ok () := id
  obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hGAct
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hPoolNeCtrl := dist_PC hDist
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok eG1.state.store p = sacBalOf tok env.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hG1Fr _ (by simp [flashFlagSlot]))
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hGPFr _ (by simp [flashFlagSlot]))
  have hSubCtrlSw : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.sweptAmount := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.1, hCtrlG1 leg.tokenId hTok addrs.controllerId]
  have hAfterPoolSw : sacBalOf leg.tokenId eAfter.state.store addrs.poolId = sacBalOf leg.tokenId env.state.store addrs.poolId := by
    rw [hCtrlAfter leg.tokenId hTok addrs.poolId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.2 addrs.poolId hBlPool.symm hPoolNeCtrl, hCtrlG1 leg.tokenId hTok addrs.poolId]
  have hAfterOther : ∀ tok p, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store p = sacBalOf tok env.state.store p := fun tok p hT hNe => by
    rw [hCtrlAfter tok hT p, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr p]; exact hCtrlG1 tok hT p
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
  obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
  refine ⟨hSwPos, hMinLe, by rw [hSubCtrlSw]; congr 1 <;> omega, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · intro hOff
    rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
      sacTransferOn_preserves_non_nonce h3 _ (fun h => hTok.2.1 h.symm) (flashFlagSlot_ne_nonce _)]
    exact hGClear (hOffEntry hOff)
  · intro tok hT; rw [h4Tok tok hT.1 addrs.controllerId]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [h3Eff.1, hSubCtrlSw]; omega
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, hAfterOther tok addrs.controllerId hT hEq]
  · intro tok parties hT _ hNodup hP hC hB; rw [sumBalances_congr fun p _ => h4Tok tok hT.1 p]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [sacTransferOn_conserves_sum hNodup hC hP h3, sumBalances_congr fun p _ => hCtrlAfter leg.tokenId hTok p]
      have hSubSum : sumBalances leg.tokenId res.2.state.store parties = sumBalances leg.tokenId eG1.state.store parties := by
        simpa [hSubSt, LedgerState.pushAuthFrame, LedgerState.popAuthFrame] using nestedSacTransfer_conserves_sum hNodup hB hC hSubTr
      rw [hSubSum]; exact sumBalances_congr fun p _ => hCtrlG1 leg.tokenId hTok p
    · rw [sacTransferOn_preserves_other_token_sum hEq h3]; exact sumBalances_congr fun p _ => hAfterOther tok p hT hEq
  · rw [h4Tok leg.tokenId hTok.1 addrs.poolId, h3Eff.2.1, hAfterPoolSw, hSubCtrlSw]; omega
  · intro tok hT hNe; rw [h4Tok tok hT.1 addrs.poolId, sacTransferOn_preserves_other_token hNe h3 addrs.poolId, hAfterOther tok addrs.poolId hT hNe]
  · intro hBlNeSw tok hT; rw [h4Tok tok hT.1 addrs.swapAggregatorId]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool, hCtrlAfter leg.tokenId hTok addrs.swapAggregatorId, hSubSt]
      dsimp only [LedgerState.popAuthFrame]; rw [hSubEff.2.2 addrs.swapAggregatorId hBlNeSw.symm hSwNeCtrl, hCtrlG1 leg.tokenId hTok addrs.swapAggregatorId]
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.swapAggregatorId, hAfterOther tok addrs.swapAggregatorId hT hEq]
  · intro aid
    have hRemNe : (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        flashFlagSlot addrs.controllerId := fun h => by simp [flashFlagSlot] at h
    rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
      sacTransferOn_preserves_non_sac_slots h3 _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm),
      hGPFr _ hRemNe, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_non_sac_slots hSubTr _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)]
    dsimp only [LedgerState.pushAuthFrame]; exact hG1Fr _ hRemNe

private theorem migrateDebtLegs_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId} {hubId : Nat}
    {env next : EnvState} {legs : List BlendDebtLeg} {mkts : List PoolMarketState}
    (hDist : addrs.Distinct) (hAllTok : ∀ d ∈ legs, TokenDisjointFromContracts addrs d.tokenId ∧ d.tokenId ≠ blendPoolId)
    (hLegs : migrateDebtLegs addrs blendPoolId hubId env legs = ok (mkts, next)) :
    (∀ d ∈ legs, 0 < d.cap ∧ 0 ≤ d.repayActual ∧ d.repayActual ≤ d.cap) ∧
    (∀ m ∈ mkts, ∃ d ∈ legs, m.cash + m.totalBorrowed = d.market.cash + d.market.totalBorrowed ∧
      m.totalSupplied = d.market.totalSupplied ∧ m.revenue = d.market.revenue) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  induction legs generalizing env next mkts with
  | nil =>
    simp only [migrateDebtLegs, ok.injEq, Prod.mk.injEq] at hLegs; obtain ⟨rfl, rfl⟩ := hLegs
    exact ⟨fun _ h => absurd h (by simp), fun _ h => absurd h (by simp), fun _ _ => rfl, fun _ _ _ _ _ _ _ _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateDebtLegs at hLegs
    obtain ⟨⟨m1, e1⟩, hStep, hLegs⟩ := result_bind_ok hLegs; obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hLegs
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegTok := hAllTok leg (by simp)
    obtain ⟨hCap, hRepNN, hRepLe, _, hMOut, _, hCtrl1, hSum1, _, _, _, _⟩ := migrateDebtLegStep_spec hDist hLegTok.1 hLegTok.2 hStep
    have hRestS := ih (fun d hd => hAllTok d (by simp [hd])) hRest
    refine ⟨?_, ?_, fun tok hT => (hRestS.2.2.1 tok hT).trans (hCtrl1 tok hT), fun tok parties hT hTBl hNodup hP hC hB => ?_⟩
    · intro d hd; rcases List.mem_cons.mp hd with rfl | hd <;> [exact ⟨hCap, hRepNN, hRepLe⟩; exact hRestS.1 d hd]
    · intro m hm; rw [← hMkts] at hm; rcases List.mem_cons.mp hm with rfl | hm
      · subst hMOut; exact ⟨leg, by simp, by dsimp; omega, rfl, rfl⟩
      · obtain ⟨d, hd, hEq⟩ := hRestS.2.1 m hm; exact ⟨d, by simp [hd], hEq⟩
    · rw [hRestS.2.2.2 tok parties hT hTBl hNodup hP hC hB, hSum1 tok parties hT hTBl hNodup hP hC hB]

private theorem migrateWithdrawLegs_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId} {hubId : Nat}
    {env next : EnvState} {legs : List BlendWithdrawLeg} {mkts : List PoolMarketState}
    (hDist : addrs.Distinct) (hAllTok : ∀ w ∈ legs, TokenDisjointFromContracts addrs w.tokenId ∧ w.tokenId ≠ blendPoolId)
    (hLegs : migrateWithdrawLegs addrs blendPoolId hubId env legs = ok (mkts, next)) :
    (∀ w ∈ legs, 0 < w.sweptAmount ∧ w.minDeposit ≤ w.sweptAmount) ∧
    (∀ m ∈ mkts, ∃ w ∈ legs, m.cash - m.totalSupplied = w.market.cash - w.market.totalSupplied ∧
      m.totalBorrowed = w.market.totalBorrowed ∧ m.revenue = w.market.revenue) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  induction legs generalizing env next mkts with
  | nil =>
    simp only [migrateWithdrawLegs, ok.injEq, Prod.mk.injEq] at hLegs; obtain ⟨rfl, rfl⟩ := hLegs
    exact ⟨fun _ h => absurd h (by simp), fun _ h => absurd h (by simp), fun _ _ => rfl, fun _ _ _ _ _ _ _ _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateWithdrawLegs at hLegs
    obtain ⟨⟨m1, e1⟩, hStep, hLegs⟩ := result_bind_ok hLegs; obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hLegs
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegTok := hAllTok leg (by simp)
    obtain ⟨hSwPos, hMinLe, hMOut, _, hCtrl1, hSum1, _, _, _, _⟩ := migrateWithdrawLegStep_spec hDist hLegTok.1 hLegTok.2 hStep
    have hRestS := ih (fun w hw => hAllTok w (by simp [hw])) hRest
    refine ⟨?_, ?_, fun tok hT => (hRestS.2.2.1 tok hT).trans (hCtrl1 tok hT), fun tok parties hT hTBl hNodup hP hC hB => ?_⟩
    · intro w hw; rcases List.mem_cons.mp hw with rfl | hw <;> [exact ⟨hSwPos, hMinLe⟩; exact hRestS.1 w hw]
    · intro m hm; rw [← hMkts] at hm; rcases List.mem_cons.mp hm with rfl | hm
      · subst hMOut; exact ⟨leg, by simp, by dsimp; omega, rfl, rfl⟩
      · obtain ⟨w, hw, hEq⟩ := hRestS.2.1 m hm; exact ⟨w, by simp [hw], hEq⟩
    · rw [hRestS.2.2.2 tok parties hT hTBl hNodup hP hC hB, hSum1 tok parties hT hTBl hNodup hP hC hB]

/-- Master soundness theorem for `migrateBlendFlow`:
proves non-empty + allowlisted Blend pool + unique positive debt caps, `repayActual ≤ cap`,
post-migration WAD USD solvency, exact preservation of pre-existing controller balances
(neither `reconcile_debt_refunds` nor `deposit_withdrawn` sweeps controller pre-existing funds),
SAC balance conservation across `parties`, and event emission. -/
theorem migrateBlendFlow_conservation_and_isolation (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env next : EnvState) (req : MigrateBlendRequest)
    (aOut : AccountPositionState) (debtMkts colMkts : List PoolMarketState)
    (parties : List Auth.ContractId)
    (hDist : addrs.Distinct)
    (hDebtToks : ∀ d ∈ req.debtLegs, TokenDisjointFromContracts addrs d.tokenId ∧ d.tokenId ≠ req.blendPoolId)
    (hColToks : ∀ w ∈ req.withdrawLegs, TokenDisjointFromContracts addrs w.tokenId ∧ w.tokenId ≠ req.blendPoolId)
    (hNodup : parties.Nodup)
    (hPoolIn : addrs.poolId ∈ parties) (hCtrlIn : addrs.controllerId ∈ parties) (hBlIn : req.blendPoolId ∈ parties)
    (hFlow : migrateBlendFlow addrs caller env req = ok ((aOut, debtMkts, colMkts), next)) :
    (req.debtLegs ≠ [] ∨ req.withdrawLegs ≠ []) ∧
    (req.debtLegs.map (·.tokenId)).Nodup ∧
    (∀ d ∈ req.debtLegs, 0 < d.cap ∧ 0 ≤ d.repayActual ∧ d.repayActual ≤ d.cap) ∧
    (∀ w ∈ req.withdrawLegs, 0 < w.sweptAmount ∧ w.minDeposit ≤ w.sweptAmount) ∧
    isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ req.blendPoolId →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨addrs.controllerId, [.symbol "migrate_blend".toUTF8],
        StellarAsset.intValue (req.withdrawLegs.map (·.sweptAmount)).sum, false, true⟩] := by
  unfold migrateBlendFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hNonEmpty, hUniq, _, _, _, _, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨appOpt, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨dm, e2⟩, hDebt, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨cm, e3⟩, hCol, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHealth, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hDebtS := migrateDebtLegs_spec hDist hDebtToks hDebt
  have hColS := migrateWithdrawLegs_spec hDist hColToks hCol
  obtain ⟨_, hTailBal, _, hTailEv⟩ := commitAccountEmit_spec h4 h5
  refine ⟨hNonEmpty, hUniq, hDebtS.1, hColS.1, requireCond_eq_ok hHealth, ?_, ?_, hTailEv⟩
  · intro tok hT
    rw [hTailBal tok hT.2.1 addrs.controllerId, hColS.2.2.1 tok hT, hDebtS.2.2.1 tok hT,
      requireAuth_preserves_sacBal h1 tok addrs.controllerId]
  · intro tok hT hTBl
    rw [sumBalances_congr fun p _ => hTailBal tok hT.2.1 p,
      hColS.2.2.2 tok parties hT hTBl hNodup hPoolIn hCtrlIn hBlIn,
      hDebtS.2.2.2 tok parties hT hTBl hNodup hPoolIn hCtrlIn hBlIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 tok p]

/-! ### 3.9 Expanded Multi-Collateral `flash_position`, Same-Market + Close `repay_with_collateral`, & 1-Stroop DeFindex Withdraw -/

structure FlashColLeg where
  tokenId : Auth.ContractId
  minDeposit : Int
  delivered : Int
  market : PoolMarketState

structure FlashRefundLeg where
  tokenId : Auth.ContractId
  delivered : Int

structure FlashPositionMultiRequest where
  accountId : Nat
  hubId : Nat
  debtTokenId : Auth.ContractId
  receiverId : Auth.ContractId
  debtAmount : Int
  debtMarket : PoolMarketState
  collaterals : List FlashColLeg
  refundAssets : List FlashRefundLeg
  account : AccountPositionState
  colPriceWad : Int
  debtPriceWad : Int
  colDecimals : Nat
  debtDecimals : Nat

private def nestedTransferListToCtrl (baseCtx : LedgerState.Context)
    (fromId ctrlId : Auth.ContractId) : List (Auth.ContractId × Int) →
    ExceptT HostError (StateM LedgerState.State) Unit
  | [] => pure ()
  | (tok, amt) :: rest => do
    let () ← (if amt > 0 then nestedSacTransfer baseCtx tok (.contract fromId) (.contract ctrlId) amt else pure ())
    nestedTransferListToCtrl baseCtx fromId ctrlId rest

private theorem nestedTransferListToCtrl_spec {baseCtx : LedgerState.Context}
    {fromId ctrlId : Auth.ContractId} {legs : List (Auth.ContractId × Int)}
    {st nextSt : LedgerState.State}
    (hNe : fromId ≠ ctrlId) (hNodup : (legs.map Prod.fst).Nodup)
    (hRun : (nestedTransferListToCtrl baseCtx fromId ctrlId legs).run st = (.ok (), nextSt)) :
    (∀ tok, tok ∉ legs.map Prod.fst → ∀ p, sacBalOf tok nextSt.store p = sacBalOf tok st.store p) ∧
    (∀ tok amt, (tok, amt) ∈ legs → 0 ≤ amt →
      sacBalOf tok nextSt.store ctrlId = sacBalOf tok st.store ctrlId + amt) ∧
    (∀ tok parties, parties.Nodup → fromId ∈ parties → ctrlId ∈ parties →
      sumBalances tok nextSt.store parties = sumBalances tok st.store parties) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ tok owner, tok ∈ legs.map Prod.fst → slot ≠ ⟨tok, .persistent, SacContractBalance.key owner⟩) →
      nextSt.store slot = st.store slot) := by
  induction legs generalizing st nextSt with
  | nil =>
    simp only [nestedTransferListToCtrl, ExceptT.run, Pure.pure, ExceptT.pure] at hRun
    have hEq : st = nextSt := (Prod.mk.inj hRun).2; subst hEq
    exact ⟨fun _ _ _ => rfl, fun _ _ h _ => absurd h (by simp), fun _ _ _ _ _ => rfl, fun _ _ _ => rfl⟩
  | cons hd rest ih =>
    rcases hd with ⟨tok0, amt0⟩
    simp only [List.map_cons, List.nodup_cons] at hNodup
    obtain ⟨hNotInRest, hNodupRest⟩ := hNodup
    unfold nestedTransferListToCtrl at hRun
    obtain ⟨⟨⟩, stMid, hOne, hRest⟩ := exceptState_bind_ok hRun
    have hIH := ih hNodupRest hRest
    have hOneS :
        (∀ tok, tok ≠ tok0 → ∀ p, sacBalOf tok stMid.store p = sacBalOf tok st.store p) ∧
        (0 ≤ amt0 → sacBalOf tok0 stMid.store ctrlId = sacBalOf tok0 st.store ctrlId + amt0) ∧
        (∀ tok parties, parties.Nodup → fromId ∈ parties → ctrlId ∈ parties →
          sumBalances tok stMid.store parties = sumBalances tok st.store parties) ∧
        (∀ slot, slot.durability ≠ .temporary →
          (∀ owner, slot ≠ ⟨tok0, .persistent, SacContractBalance.key owner⟩) →
          stMid.store slot = st.store slot) := by
      by_cases hPos : amt0 > 0
      · simp only [hPos, ↓reduceIte] at hOne
        have hEff := (nestedSacTransfer_balance_effect hOne).2.2 hNe
        refine ⟨fun tok hN p => nestedSacTransfer_preserves_other_token hN hOne p,
          fun _ => hEff.2.1, fun tok parties hP hF hC => ?_,
          fun slot hNT hNon => nestedSacTransfer_preserves_non_sac_slots hOne slot hNT hNon⟩
        by_cases hEq : tok = tok0
        · subst hEq; exact nestedSacTransfer_conserves_sum hP hF hC hOne
        · exact sumBalances_congr fun p _ => nestedSacTransfer_preserves_other_token hEq hOne p
      · simp only [hPos, ↓reduceIte, ExceptT.run, Pure.pure, ExceptT.pure] at hOne
        have hEq : st = stMid := (Prod.mk.inj hOne).2; subst hEq
        refine ⟨fun _ _ _ => rfl, fun hNN => by omega, fun _ _ _ _ _ => rfl, fun _ _ _ => rfl⟩
    refine ⟨fun tok hNotIn p => ?_, fun tok amt hMem hNN => ?_, fun tok parties hP hF hC => ?_,
      fun slot hNT hNon => ?_⟩
    · have hNe0 : tok ≠ tok0 := fun h => hNotIn (by simp [h])
      have hNotR : tok ∉ rest.map Prod.fst := fun h => hNotIn (by simp [h])
      rw [hIH.1 tok hNotR p, hOneS.1 tok hNe0 p]
    · simp only [List.mem_cons] at hMem
      rcases hMem with ⟨rfl, rfl⟩ | hInRest
      · rw [hIH.1 tok0 hNotInRest ctrlId, hOneS.2.1 hNN]
      · have hNe0 : tok ≠ tok0 := fun hEq => hNotInRest (hEq ▸ List.mem_map.mpr ⟨(tok, amt), hInRest, rfl⟩)
        rw [hIH.2.1 tok amt hInRest hNN, hOneS.1 tok hNe0 ctrlId]
    · rw [hIH.2.2.1 tok parties hP hF hC, hOneS.2.2.1 tok parties hP hF hC]
    · rw [hIH.2.2.2 slot hNT (fun t ow ht => hNon t ow (by simp [ht])),
        hOneS.2.2.2 slot hNT (fun ow => hNon tok0 ow (by simp))]

private def collectCollateralDeposits (addrs : ProtocolAddrs) (hubId : Nat)
    (befores : Auth.ContractId → Int) : List FlashColLeg → EnvState →
    Result ((Int × List PoolMarketState) × EnvState)
  | [], env => ok ((0, []), env)
  | c :: rest, env => do
    let delta := sacBalOf c.tokenId env.state.store addrs.controllerId - befores c.tokenId
    let () ← requireCond (decide (0 < delta ∧ c.minDeposit ≤ delta))
    let e1 ← sacTransferOn env c.tokenId (.contract addrs.controllerId) (.contract addrs.poolId) delta
    let m1 : PoolMarketState :=
      { c.market with cash := c.market.cash + delta, totalSupplied := c.market.totalSupplied + delta }
    let e2 ← invokeWriteEmit e1 addrs.poolId "pool_supply" [StellarAsset.intValue delta]
      poolMarketCodec ⟨hubId, c.tokenId⟩ m1 "pool_flash_supply" (StellarAsset.intValue delta)
    let restRes ← collectCollateralDeposits addrs hubId befores rest e2
    ok ((delta + restRes.1.1, m1 :: restRes.1.2), restRes.2)

private def refundListedAssets (addrs : ProtocolAddrs) (recipient : StellarAsset.Address)
    (befores : Auth.ContractId → Int) : List FlashRefundLeg → EnvState → Result EnvState
  | [], env => ok env
  | r :: rest, env => do
    let delta := sacBalOf r.tokenId env.state.store addrs.controllerId - befores r.tokenId
    let e1 ← if delta > 0 then
        sacTransferOn env r.tokenId (.contract addrs.controllerId) recipient delta
      else ok env
    refundListedAssets addrs recipient befores rest e1

/-- Expanded multi-collateral `flashPositionMultiFlow` (`contracts/controller/src/strategies/flash_position.rs`):
supports multiple collaterals, `refund_assets` disjoint from `collaterals` (explicitly allowing
`debtTokenId ∈ refundAssets`), `withFlashGuard` reentrancy guard, and strictly delta-only
`refund_listed_assets` + `collect_collateral_deposits` so pre-existing controller balance
(including for `debtTokenId`) can never be swept. -/
def flashPositionMultiFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : FlashPositionMultiRequest) :
    Result ((AccountPositionState × PoolMarketState × List PoolMarketState × Int) × EnvState) := do
  let () ← requireNotPaused addrs env
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireNotFlashLoaning addrs e1
  let () ← requireCond (req.debtMarket.isFlashloanable &&
    decide (0 < req.debtAmount ∧ req.debtAmount ≤ req.debtMarket.cash ∧
      req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
      caller ≠ .contract addrs.controllerId ∧
      req.collaterals ≠ [] ∧
      (req.collaterals.map (·.tokenId)).Nodup ∧
      (req.refundAssets.map (·.tokenId)).Nodup ∧
      (∀ c ∈ req.collaterals, c.tokenId ∉ req.refundAssets.map (·.tokenId)) ∧
      (∀ c ∈ req.collaterals, 0 < c.minDeposit ∧ 0 ≤ c.delivered) ∧
      (∀ r ∈ req.refundAssets, 0 ≤ r.delivered) ∧
      0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  let debtMkt1 : PoolMarketState :=
    { req.debtMarket with cash := req.debtMarket.cash - req.debtAmount, totalBorrowed := req.debtMarket.totalBorrowed + req.debtAmount }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "pool_borrow" [StellarAsset.intValue req.debtAmount]
    req.debtTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.debtAmount
    poolMarketCodec ⟨req.hubId, req.debtTokenId⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue req.debtAmount)
  let e3 ← sacTransferOn e2 req.debtTokenId (.contract addrs.controllerId) (.contract req.receiverId) req.debtAmount
  let beforeSnap := fun tok => sacBalOf tok e3.state.store addrs.controllerId
  let deliveryList : List (Auth.ContractId × Int) :=
    (req.collaterals.map (fun c => (c.tokenId, c.delivered))) ++
    (req.refundAssets.map (fun r => (r.tokenId, r.delivered)))
  let ((), eAfterCb) ← withFlashGuard addrs e3 fun eGuard => do
    let res ← HostBridge.invokeContract eGuard req.receiverId "execute_flash_position" []
      (do nestedTransferListToCtrl eGuard.ctx req.receiverId addrs.controllerId deliveryList; pure .void)
    ok ((), res.2)
  let ((colAdded, colMkts), e5) ← collectCollateralDeposits addrs req.hubId beforeSnap req.collaterals eAfterCb
  let e6 ← refundListedAssets addrs caller beforeSnap req.refundAssets e5
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral + colAdded, debt := req.account.debt + req.debtAmount }
  let () ← requireCond (decide (0 < nextAccount.collateral ∧ 0 < nextAccount.debt))
  let () ← requireCond (isHealthyUsdWad nextAccount.collateral nextAccount.debt nextAccount.ltvBps
    req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals)
  let e7 ← storageSetOn e6 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e8 ← emitEventOn e7 addrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  ok ((nextAccount, debtMkt1, colMkts, colAdded), e8)

theorem flashPositionMultiFlow_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : FlashPositionMultiRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (flashPositionMultiFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionMultiFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem flashPositionMultiFlow_refund_col_overlap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionMultiRequest)
    (c : FlashColLeg) (hCol : c ∈ req.collaterals) (hOverlap : c.tokenId ∈ req.refundAssets.map (·.tokenId)) :
    HostBridge.runAtomic (flashPositionMultiFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionMultiFlow; step_notpaused; step_auth; step_noflash
  cases hC : (req.debtMarket.isFlashloanable &&
      decide (0 < req.debtAmount ∧ req.debtAmount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ addrs.poolId ∧ req.receiverId ≠ addrs.controllerId ∧
        caller ≠ .contract addrs.controllerId ∧
        req.collaterals ≠ [] ∧
        (req.collaterals.map (·.tokenId)).Nodup ∧
        (req.refundAssets.map (·.tokenId)).Nodup ∧
        (∀ c ∈ req.collaterals, c.tokenId ∉ req.refundAssets.map (·.tokenId)) ∧
        (∀ c ∈ req.collaterals, 0 < c.minDeposit ∧ 0 ≤ c.delivered) ∧
        (∀ r ∈ req.refundAssets, 0 ≤ r.delivered) ∧
        0 < req.colPriceWad ∧ 0 < req.debtPriceWad))
  · simp
  · exfalso
    rw [Bool.and_eq_true, decide_eq_true_eq] at hC
    exact hC.2.2.2.2.2.2.2.2.2.1 c hCol hOverlap

private theorem collectCollateralDeposits_spec {addrs : ProtocolAddrs} {hubId : Nat}
    {befores : Auth.ContractId → Int} {cols : List FlashColLeg} {env next : EnvState}
    {tot : Int} {mkts : List PoolMarketState}
    (hDist : addrs.Distinct) (hCols : ∀ c ∈ cols, TokenDisjointFromContracts addrs c.tokenId)
    (hUniq : (cols.map (·.tokenId)).Nodup)
    (hPre : ∀ c ∈ cols, 0 ≤ sacBalOf c.tokenId env.state.store addrs.controllerId - befores c.tokenId ∧
      sacBalOf c.tokenId env.state.store addrs.controllerId - befores c.tokenId = c.delivered)
    (hCollect : collectCollateralDeposits addrs hubId befores cols env = ok ((tot, mkts), next)) :
    tot = (cols.map (·.delivered)).sum ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      (tok ∈ cols.map (·.tokenId) → sacBalOf tok next.state.store addrs.controllerId = befores tok) ∧
      (tok ∉ cols.map (·.tokenId) →
        ∀ p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p)) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok →
      parties.Nodup → addrs.controllerId ∈ parties → addrs.poolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  induction cols generalizing env next tot mkts with
  | nil =>
    simp only [collectCollateralDeposits, ok.injEq, Prod.mk.injEq] at hCollect
    obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hCollect
    exact ⟨rfl, fun tok _ => ⟨fun h => absurd h (by simp), fun _ _ => rfl⟩, fun _ _ _ _ _ _ => rfl⟩
  | cons c rest ih =>
    unfold collectCollateralDeposits at hCollect
    obtain ⟨⟨⟩, _, hCollect⟩ := result_bind_ok hCollect
    obtain ⟨e1, h1, hCollect⟩ := result_bind_ok hCollect
    obtain ⟨e2, h2, hCollect⟩ := result_bind_ok hCollect
    obtain ⟨⟨⟨rSum, rMkts⟩, e3⟩, hRest, hRet⟩ := result_bind_ok hCollect
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨⟨hTot, hMkts⟩, rfl⟩ := hRet
    have hCTok := hCols c (by simp)
    have hPoolNeCtrl := dist_PC hDist
    have h1Eff := (sacTransferOn_balance_effect h1).2.2 hPoolNeCtrl.symm
    obtain ⟨_, _, h2Tok, _⟩ := invokeWriteEmit_spec h2
    simp only [List.map_cons, List.nodup_cons] at hUniq
    obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    have hCDeliv := (hPre c (by simp)).2
    have hE2Ctrl : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
        sacBalOf tok e2.state.store p = sacBalOf tok e1.state.store p :=
      fun tok hT p => h2Tok tok hT.1 p
    have hE2Rest : ∀ c' ∈ rest, 0 ≤ sacBalOf c'.tokenId e2.state.store addrs.controllerId - befores c'.tokenId ∧
        sacBalOf c'.tokenId e2.state.store addrs.controllerId - befores c'.tokenId = c'.delivered := by
      intro c' hc'
      have hNe : c'.tokenId ≠ c.tokenId := fun hEq => hNotInRest (hEq ▸ List.mem_map.mpr ⟨c', hc', rfl⟩)
      have hC'Tok := hCols c' (by simp [hc'])
      rw [hE2Ctrl c'.tokenId hC'Tok addrs.controllerId, sacTransferOn_preserves_other_token hNe h1 addrs.controllerId]
      exact hPre c' (by simp [hc'])
    have hIH := ih (fun c' hc' => hCols c' (by simp [hc'])) hNodupRest hE2Rest hRest
    refine ⟨by rw [← hTot]; simp [List.map_cons, List.sum_cons, hCDeliv, hIH.1], fun tok hT => ⟨?_, ?_⟩, ?_⟩
    · intro hMem; simp only [List.map_cons, List.mem_cons] at hMem
      rcases hMem with rfl | hInR
      · rw [(hIH.2.1 c.tokenId hCTok).2 hNotInRest addrs.controllerId, hE2Ctrl c.tokenId hCTok addrs.controllerId, h1Eff.1]; omega
      · exact (hIH.2.1 tok hT).1 hInR
    · intro hNotIn p
      have hNe0 : tok ≠ c.tokenId := fun h => hNotIn (by simp [h])
      have hNotR : tok ∉ rest.map (·.tokenId) := fun h => hNotIn (by simp [h])
      rw [(hIH.2.1 tok hT).2 hNotR p, hE2Ctrl tok hT p, sacTransferOn_preserves_other_token hNe0 h1 p]
    · intro tok parties hT hNodup hC hP
      rw [hIH.2.2 tok parties hT hNodup hC hP, sumBalances_congr fun p _ => hE2Ctrl tok hT p]
      by_cases hEq : tok = c.tokenId
      · subst hEq; exact sacTransferOn_conserves_sum hNodup hC hP h1
      · exact sacTransferOn_preserves_other_token_sum hEq h1

private theorem refundListedAssets_spec {addrs : ProtocolAddrs} {recCid : Auth.ContractId}
    {befores : Auth.ContractId → Int} {refs : List FlashRefundLeg} {env next : EnvState}
    (_hDist : addrs.Distinct) (hRecNeCtrl : recCid ≠ addrs.controllerId)
    (hUniq : (refs.map (·.tokenId)).Nodup)
    (hPre : ∀ r ∈ refs, 0 ≤ sacBalOf r.tokenId env.state.store addrs.controllerId - befores r.tokenId)
    (hRef : refundListedAssets addrs (.contract recCid) befores refs env = ok next) :
    (∀ tok, (tok ∈ refs.map (·.tokenId) → sacBalOf tok next.state.store addrs.controllerId = befores tok) ∧
      (tok ∉ refs.map (·.tokenId) → ∀ p, sacBalOf tok next.state.store p = sacBalOf tok env.state.store p)) ∧
    (∀ tok parties, parties.Nodup → addrs.controllerId ∈ parties → recCid ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  induction refs generalizing env next with
  | nil =>
    simp only [refundListedAssets, ok.injEq] at hRef; subst hRef
    exact ⟨fun _ => ⟨fun h => absurd h (by simp), fun _ _ => rfl⟩, fun _ _ _ _ _ => rfl⟩
  | cons r rest ih =>
    unfold refundListedAssets at hRef
    obtain ⟨e1, h1, hRest⟩ := result_bind_ok hRef
    simp only [List.map_cons, List.nodup_cons] at hUniq
    obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    have hE1Spec :
        sacBalOf r.tokenId e1.state.store addrs.controllerId = befores r.tokenId ∧
        (∀ tok, tok ≠ r.tokenId → ∀ p, sacBalOf tok e1.state.store p = sacBalOf tok env.state.store p) ∧
        (∀ tok parties, parties.Nodup → addrs.controllerId ∈ parties → recCid ∈ parties →
          sumBalances tok e1.state.store parties = sumBalances tok env.state.store parties) := by
      by_cases hPos : sacBalOf r.tokenId env.state.store addrs.controllerId - befores r.tokenId > 0
      · simp only [hPos, ↓reduceIte] at h1
        have hEff := (sacTransferOn_balance_effect h1).2.2 hRecNeCtrl.symm
        refine ⟨by rw [hEff.1]; omega, fun tok hNe p => sacTransferOn_preserves_other_token hNe h1 p,
          fun tok parties hNodup hC hU => ?_⟩
        by_cases hEq : tok = r.tokenId
        · subst hEq; exact sacTransferOn_conserves_sum hNodup hC hU h1
        · exact sacTransferOn_preserves_other_token_sum hEq h1
      · simp only [hPos, ↓reduceIte, ok.injEq] at h1; subst h1
        have hPre0 := hPre r (by simp)
        exact ⟨by omega, fun _ _ _ => rfl, fun _ _ _ _ _ => rfl⟩
    have hPreRest : ∀ r' ∈ rest, 0 ≤ sacBalOf r'.tokenId e1.state.store addrs.controllerId - befores r'.tokenId := by
      intro r' hr'
      have hNe : r'.tokenId ≠ r.tokenId := fun h => hNotInRest (h ▸ List.mem_map.mpr ⟨r', hr', rfl⟩)
      rw [hE1Spec.2.1 r'.tokenId hNe addrs.controllerId]
      exact hPre r' (by simp [hr'])
    have hIH := ih hNodupRest hPreRest hRest
    refine ⟨fun tok => ⟨?_, ?_⟩, fun tok parties hNodup hC hU => ?_⟩
    · intro hMem; simp only [List.map_cons, List.mem_cons] at hMem
      rcases hMem with rfl | hInR
      · rw [(hIH.1 r.tokenId).2 hNotInRest addrs.controllerId, hE1Spec.1]
      · exact (hIH.1 tok).1 hInR
    · intro hNotIn p
      have hNe0 : tok ≠ r.tokenId := fun h => hNotIn (by simp [h])
      have hNotR : tok ∉ rest.map (·.tokenId) := fun h => hNotIn (by simp [h])
      rw [(hIH.1 tok).2 hNotR p, hE1Spec.2.1 tok hNe0 p]
    · rw [hIH.2 tok parties hNodup hC hU, hE1Spec.2.2 tok parties hNodup hC hU]

/-- Pre-existing controller balance isolation for `flashPositionMultiFlow`, including
the explicit case where `req.debtTokenId ∈ req.refundAssets`: `refund_listed_assets` only refunds
post-`mint_and_forward` deltas, preserving `sacBalOf tok next addrs.controllerId = sacBalOf tok env addrs.controllerId`
and conserving SAC balances across all parties. -/
theorem flashPositionMultiFlow_conservation_and_refund_isolation (addrs : ProtocolAddrs)
    (env next : EnvState) (req : FlashPositionMultiRequest)
    (aOut : AccountPositionState) (debtMktOut : PoolMarketState) (colMkts : List PoolMarketState)
    (colAdded : Int) (parties : List Auth.ContractId)
    (hDist : addrs.Distinct)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColToks : ∀ c ∈ req.collaterals, TokenDisjointFromContracts addrs c.tokenId)
    (hRefToks : ∀ r ∈ req.refundAssets, TokenDisjointFromContracts addrs r.tokenId)
    (hNodup : parties.Nodup)
    (hPoolIn : addrs.poolId ∈ parties) (hCtrlIn : addrs.controllerId ∈ parties)
    (hRecvIn : req.receiverId ∈ parties) (hUserIn : addrs.userId ∈ parties)
    (hFlow : flashPositionMultiFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, debtMktOut, colMkts, colAdded), next)) :
    req.debtMarket.isFlashloanable = true ∧
    0 < aOut.collateral ∧ 0 < aOut.debt ∧
    isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps
      req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    (∀ c ∈ req.collaterals, sacBalOf c.tokenId next.state.store addrs.controllerId =
      sacBalOf c.tokenId env.state.store addrs.controllerId) ∧
    (∀ r ∈ req.refundAssets, sacBalOf r.tokenId next.state.store addrs.controllerId =
      sacBalOf r.tokenId env.state.store addrs.controllerId) ∧
    sumBalances req.debtTokenId next.state.store parties = sumBalances req.debtTokenId env.state.store parties ∧
    (∀ c ∈ req.collaterals, sumBalances c.tokenId next.state.store parties = sumBalances c.tokenId env.state.store parties) ∧
    (∀ r ∈ req.refundAssets, sumBalances r.tokenId next.state.store parties = sumBalances r.tokenId env.state.store parties) := by
  unfold flashPositionMultiFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCond := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCond
  have hEnabled := hCond.1
  have ⟨hPosDebt, _, _, hRecvNeCtrl, _, _, hColNodup, hRefNodup, hDisjCR, hColB, hRefB, _, _⟩ :=
    of_decide_eq_true hCond.2
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨⟩, eAfterCb⟩, hGuard, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨colSum, cm⟩, e5⟩, hCol, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, hRef, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hOpen, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hHealth, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hPoolNeCtrl := dist_PC hDist
  obtain ⟨_, _, _, h2Eff, h2Sum, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h2
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hRecvNeCtrl.symm
  have hE3CtrlEq : ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok e3.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId := by
    intro tok hT
    by_cases hEq : tok = req.debtTokenId
    · subst hEq
      rw [h3Eff.1, (h2Eff hPoolNeCtrl).2.1, requireAuth_preserves_sacBal h1 req.debtTokenId addrs.controllerId]; omega
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, h2Other tok hEq hT.1 addrs.controllerId,
        requireAuth_preserves_sacBal h1 tok addrs.controllerId]
  have hE3SumEq : ∀ tok, TokenDisjointFromContracts addrs tok →
      sumBalances tok e3.state.store parties = sumBalances tok env.state.store parties := by
    intro tok hT
    by_cases hEq : tok = req.debtTokenId
    · subst hEq
      rw [sacTransferOn_conserves_sum hNodup hCtrlIn hRecvIn h3, h2Sum parties hNodup hPoolIn hCtrlIn,
        sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.debtTokenId p]
    · rw [sacTransferOn_preserves_other_token_sum hEq h3,
        sumBalances_congr fun p _ => h2Other tok hEq hT.1 p,
        sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 tok p]
  obtain ⟨eG1, eG2, hGAct, _, hG1Fr, _, hGPFr⟩ := withFlashGuard_frame hGuard
  obtain ⟨resCb, hCb, hRetG⟩ := result_bind_ok hGAct
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨childSt, _, hCbRun, hCbSt⟩ := HostBridge.invokeContract_elim hCb
  obtain ⟨⟨⟩, stDeliv, hDelivRun, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hCbPure
  have hChEq : stDeliv = childSt := (Prod.mk.inj hCbPure).2; subst hChEq
  let delivList := (req.collaterals.map (fun c => (c.tokenId, c.delivered))) ++
    (req.refundAssets.map (fun r => (r.tokenId, r.delivered)))
  have hDelivMap : delivList.map Prod.fst = (req.collaterals.map (·.tokenId)) ++ (req.refundAssets.map (·.tokenId)) := by
    simp [delivList, Function.comp_def]
  have hDelivNodup : (delivList.map Prod.fst).Nodup := by
    rw [hDelivMap, List.nodup_append]
    refine ⟨hColNodup, hRefNodup, fun tok hMemC a hMemR hEq => by
      subst hEq
      rcases List.mem_map.mp hMemC with ⟨c, hc, rfl⟩
      exact hDisjCR c hc hMemR⟩
  have hDelivS := nestedTransferListToCtrl_spec hRecvNeCtrl hDelivNodup hDelivRun
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eG1.state.store p = sacBalOf tok e3.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hG1Fr _ (by simp [flashFlagSlot]))
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfterCb.state.store p = sacBalOf tok resCb.2.state.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq (hGPFr _ (by simp [flashFlagSlot]))
  have hAfterBal : ∀ tok amt, (tok, amt) ∈ delivList → 0 ≤ amt →
      TokenDisjointFromContracts addrs tok →
      sacBalOf tok eAfterCb.state.store addrs.controllerId = sacBalOf tok e3.state.store addrs.controllerId + amt := by
    intro tok amt hMem hNN hT
    rw [hCtrlAfter tok hT addrs.controllerId, hCbSt]
    dsimp only [LedgerState.popAuthFrame]
    rw [hDelivS.2.1 tok amt hMem hNN]
    dsimp only [LedgerState.pushAuthFrame]
    exact congrArg (· + amt) (hCtrlG1 tok hT addrs.controllerId)
  have hAfterNotIn : ∀ tok, tok ∉ delivList.map Prod.fst → TokenDisjointFromContracts addrs tok →
      sacBalOf tok eAfterCb.state.store addrs.controllerId = sacBalOf tok e3.state.store addrs.controllerId := by
    intro tok hNot hT
    rw [hCtrlAfter tok hT addrs.controllerId, hCbSt]
    dsimp only [LedgerState.popAuthFrame]
    rw [hDelivS.1 tok hNot addrs.controllerId]
    dsimp only [LedgerState.pushAuthFrame]
    exact hCtrlG1 tok hT addrs.controllerId
  have hAfterSum : ∀ tok, TokenDisjointFromContracts addrs tok →
      sumBalances tok eAfterCb.state.store parties = sumBalances tok env.state.store parties := by
    intro tok hT
    have hPopEq : sumBalances tok resCb.2.state.store parties = sumBalances tok stDeliv.store parties := by
      rw [hCbSt]; rfl
    have hDelivSum : sumBalances tok stDeliv.store parties = sumBalances tok eG1.state.store parties := by
      simpa [LedgerState.pushAuthFrame] using hDelivS.2.2.1 tok parties hNodup hRecvIn hCtrlIn
    rw [sumBalances_congr fun p _ => hCtrlAfter tok hT p, hPopEq, hDelivSum,
      sumBalances_congr fun p _ => hCtrlG1 tok hT p, hE3SumEq tok hT]
  have hPreCols : ∀ c ∈ req.collaterals,
      0 ≤ sacBalOf c.tokenId eAfterCb.state.store addrs.controllerId - sacBalOf c.tokenId e3.state.store addrs.controllerId ∧
      sacBalOf c.tokenId eAfterCb.state.store addrs.controllerId - sacBalOf c.tokenId e3.state.store addrs.controllerId = c.delivered := by
    intro c hc
    have ⟨_, hDelivNN⟩ := hColB c hc
    have hMem : (c.tokenId, c.delivered) ∈ delivList :=
      List.mem_append.mpr (Or.inl (List.mem_map.mpr ⟨c, hc, rfl⟩))
    have hEq := hAfterBal c.tokenId c.delivered hMem hDelivNN (hColToks c hc)
    rw [hEq]; exact ⟨by omega, by omega⟩
  have hColS := collectCollateralDeposits_spec hDist hColToks hColNodup hPreCols hCol
  have hPreRefs : ∀ r ∈ req.refundAssets,
      0 ≤ sacBalOf r.tokenId e5.state.store addrs.controllerId - sacBalOf r.tokenId e3.state.store addrs.controllerId := by
    intro r hr
    have hRefNN := hRefB r hr
    have hNotC : r.tokenId ∉ req.collaterals.map (·.tokenId) := by
      intro hMem; simp only [List.mem_map] at hMem; obtain ⟨c, hc, hEq⟩ := hMem
      exact hDisjCR c hc (hEq ▸ List.mem_map.mpr ⟨r, hr, rfl⟩)
    have hMem : (r.tokenId, r.delivered) ∈ delivList :=
      List.mem_append.mpr (Or.inr (List.mem_map.mpr ⟨r, hr, rfl⟩))
    rw [(hColS.2.1 r.tokenId (hRefToks r hr)).2 hNotC addrs.controllerId,
      hAfterBal r.tokenId r.delivered hMem hRefNN (hRefToks r hr)]
    omega
  have hRefS := refundListedAssets_spec hDist (dist_UC hDist) hRefNodup hPreRefs hRef
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h7 h8
  have ⟨hOpenCol, hOpenDebt⟩ := of_decide_eq_true (requireCond_eq_ok hOpen)
  refine ⟨hEnabled, hOpenCol, hOpenDebt, requireCond_eq_ok hHealth, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.controllerId]
    by_cases hR : req.debtTokenId ∈ req.refundAssets.map (·.tokenId)
    · rw [(hRefS.1 req.debtTokenId).1 hR, hE3CtrlEq req.debtTokenId hDebtTok]
    · rw [(hRefS.1 req.debtTokenId).2 hR addrs.controllerId]
      by_cases hCIn : req.debtTokenId ∈ req.collaterals.map (·.tokenId)
      · rw [(hColS.2.1 req.debtTokenId hDebtTok).1 hCIn, hE3CtrlEq req.debtTokenId hDebtTok]
      · rw [(hColS.2.1 req.debtTokenId hDebtTok).2 hCIn addrs.controllerId]
        have hNotDeliv : req.debtTokenId ∉ delivList.map Prod.fst := by
          simp only [delivList, List.map_append, List.map_map, List.mem_append, not_or]
          exact ⟨by simpa [Function.comp] using hCIn, by simpa [Function.comp] using hR⟩
        rw [hAfterNotIn req.debtTokenId hNotDeliv hDebtTok, hE3CtrlEq req.debtTokenId hDebtTok]
  · intro c hc
    have hCT := hColToks c hc
    have hCIn : c.tokenId ∈ req.collaterals.map (·.tokenId) := List.mem_map.mpr ⟨c, hc, rfl⟩
    rw [hTailBal c.tokenId hCT.2.1 addrs.controllerId,
      (hRefS.1 c.tokenId).2 (hDisjCR c hc) addrs.controllerId,
      (hColS.2.1 c.tokenId hCT).1 hCIn, hE3CtrlEq c.tokenId hCT]
  · intro r hr
    have hRT := hRefToks r hr
    have hRIn : r.tokenId ∈ req.refundAssets.map (·.tokenId) := List.mem_map.mpr ⟨r, hr, rfl⟩
    rw [hTailBal r.tokenId hRT.2.1 addrs.controllerId, (hRefS.1 r.tokenId).1 hRIn, hE3CtrlEq r.tokenId hRT]
  · rw [sumBalances_congr fun p _ => hTailBal req.debtTokenId hDebtTok.2.1 p,
      hRefS.2 req.debtTokenId parties hNodup hCtrlIn hUserIn,
      hColS.2.2 req.debtTokenId parties hDebtTok hNodup hCtrlIn hPoolIn, hAfterSum req.debtTokenId hDebtTok]
  · intro c hc
    have hCT := hColToks c hc
    rw [sumBalances_congr fun p _ => hTailBal c.tokenId hCT.2.1 p,
      hRefS.2 c.tokenId parties hNodup hCtrlIn hUserIn,
      hColS.2.2 c.tokenId parties hCT hNodup hCtrlIn hPoolIn, hAfterSum c.tokenId hCT]
  · intro r hr
    have hRT := hRefToks r hr
    rw [sumBalances_congr fun p _ => hTailBal r.tokenId hRT.2.1 p,
      hRefS.2 r.tokenId parties hNodup hCtrlIn hUserIn,
      hColS.2.2 r.tokenId parties hRT hNodup hCtrlIn hPoolIn, hAfterSum r.tokenId hRT]

structure RepayWithCollateralExpandedRequest where
  accountId : Nat
  hubId : Nat
  colTokenId : Auth.ContractId
  debtTokenId : Auth.ContractId
  colAmount : Int
  isSameMarket : Bool
  swapRequested : Bool
  closePosition : Bool
  minDebtOut : Int
  swappedDebtOut : Int
  swapFeeBps : Nat
  prevSwapFeeAccrued : Int
  colMarket : PoolMarketState
  debtMarket : PoolMarketState
  account : AccountPositionState

/-- Expanded `repay_debt_with_collateral` (`contracts/controller/src/strategies/repay_debt_with_collateral.rs`):
adds faithful same-market `net_settle_collateral_against_debt` (`colTokenId = debtTokenId`,
`swap` must be empty, zero SAC transfers) and `close_position` zero-debt gate
(`nextAccount.debt = 0` before `execute_withdraw_all`). -/
def repayWithCollateralExpandedFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : RepayWithCollateralExpandedRequest) :
    Result ((AccountPositionState × PoolMarketState × PoolMarketState × Int) × EnvState) := do
  let () ← requireNotPaused addrs env
  let e1 ← HostBridge.requireAuth env caller
  let () ← requireCond (decide (0 < req.colAmount ∧ req.colAmount ≤ req.account.collateral ∧ 0 < req.account.debt))
  if req.isSameMarket then
    let () ← requireCond (decide (req.colTokenId = req.debtTokenId ∧ req.swapRequested = false))
    let settled := min req.colAmount req.account.debt
    let colMkt1 : PoolMarketState := { req.colMarket with totalSupplied := req.colMarket.totalSupplied - settled }
    let debtMkt1 : PoolMarketState := { req.debtMarket with totalBorrowed := req.debtMarket.totalBorrowed - settled }
    let acct1 : AccountPositionState :=
      { req.account with collateral := req.account.collateral - settled, debt := req.account.debt - settled }
    let () ← requireCond acct1.isHealthyLtv
    let (acctFinal, colMktFinal, eMid) ←
      if req.closePosition then do
        let () ← requireCond (decide (acct1.debt = 0 ∧ acct1.debtAlt = 0))
        let wd := acct1.collateral
        let () ← requireCond (decide (wd ≤ colMkt1.cash))
        let colMkt2 : PoolMarketState := { colMkt1 with cash := colMkt1.cash - wd, totalSupplied := colMkt1.totalSupplied - wd }
        let eW ← if wd > 0 then
            invokeTransferWriteEmit e1 addrs.poolId "withdraw_all" [StellarAsset.intValue wd]
              req.colTokenId (.contract addrs.poolId) caller wd
              poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMkt2 "pool_withdraw" (StellarAsset.intValue wd)
          else ok e1
        ok ({ acct1 with collateral := 0 }, colMkt2, eW)
      else
        ok (acct1, colMkt1, e1)
    let e2 ← storageSetOn eMid addrs.controllerId controllerAccountCodec req.accountId acctFinal
    let e3 ← emitEventOn e2 addrs.controllerId [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue settled)
    ok ((acctFinal, colMktFinal, debtMkt1, settled), e3)
  else
    let () ← requireCond (decide (req.colTokenId ≠ req.debtTokenId ∧ req.swapRequested = true ∧
      req.colAmount ≤ req.colMarket.cash))
    let colMkt1 : PoolMarketState :=
      { req.colMarket with cash := req.colMarket.cash - req.colAmount, totalSupplied := req.colMarket.totalSupplied - req.colAmount }
    let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw" [StellarAsset.intValue req.colAmount]
      req.colTokenId (.contract addrs.poolId) (.contract addrs.controllerId) req.colAmount
      poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMkt1 "pool_withdraw" (StellarAsset.intValue req.colAmount)
    let swapRes ← swapLeg addrs e2 req.colTokenId req.debtTokenId
      req.colAmount req.minDebtOut req.swappedDebtOut req.swapFeeBps req.prevSwapFeeAccrued
    let debtOut := swapRes.1.2
    let e4 := swapRes.2
    let netRepay := min debtOut req.account.debt
    let excess := debtOut - netRepay
    let acct1 : AccountPositionState :=
      { req.account with collateral := req.account.collateral - req.colAmount, debt := req.account.debt - netRepay }
    let debtMkt1 : PoolMarketState :=
      { req.debtMarket with cash := req.debtMarket.cash + netRepay, totalBorrowed := req.debtMarket.totalBorrowed - netRepay }
    let e9 ← repayPoolCommitLeg addrs caller e4 req.hubId req.accountId req.debtTokenId
      debtOut netRepay excess req.debtMarket acct1 "repay_with_collateral"
    if req.closePosition then do
      let () ← requireCond (decide (acct1.debt = 0 ∧ acct1.debtAlt = 0))
      let wd := acct1.collateral
      let () ← requireCond (decide (wd ≤ colMkt1.cash))
      let colMkt2 : PoolMarketState := { colMkt1 with cash := colMkt1.cash - wd, totalSupplied := colMkt1.totalSupplied - wd }
      let eW ← if wd > 0 then
          invokeTransferWriteEmit e9 addrs.poolId "withdraw_all" [StellarAsset.intValue wd]
            req.colTokenId (.contract addrs.poolId) caller wd
            poolMarketCodec ⟨req.hubId, req.colTokenId⟩ colMkt2 "pool_withdraw" (StellarAsset.intValue wd)
        else ok e9
      let acctFinal := { acct1 with collateral := 0 }
      let eF1 ← storageSetOn eW addrs.controllerId controllerAccountCodec req.accountId acctFinal
      let eF2 ← emitEventOn eF1 addrs.controllerId [.symbol "close_position".toUTF8] (StellarAsset.intValue wd)
      ok ((acctFinal, colMkt2, debtMkt1, netRepay), eF2)
    else
      ok ((acct1, colMkt1, debtMkt1, netRepay), e9)

theorem repayWithCollateralExpanded_unauthorized_rollback (addrs : ProtocolAddrs)
    (caller : SourceAccountAuth.Account) (env : EnvState) (req : RepayWithCollateralExpandedRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : caller ≠ env.state.auth.source) :
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs (.account caller)) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralExpandedFlow; step_notpaused
  simp [HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem repayWithCollateralExpanded_same_market_nonzero_swap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralExpandedRequest)
    (hSame : req.isSameMarket = true) (hSwap : req.swapRequested = true) :
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralExpandedFlow
  step_notpaused; step_auth; step_cond
  simp [hSame, hSwap]

theorem repayWithCollateralExpanded_close_position_nonzero_debt_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralExpandedRequest)
    (hSame : req.isSameMarket = true) (hClose : req.closePosition = true)
    (hResidualDebt : req.account.debt - min req.colAmount req.account.debt > 0) :
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralExpandedFlow
  step_notpaused; step_auth; step_cond
  simp only [hSame, ↓reduceIte]
  step_cond; step_cond
  simp only [hClose, ↓reduceIte]
  have hF : decide (req.account.debt - min req.colAmount req.account.debt = 0 ∧ req.account.debtAlt = 0) = false := by
    simp; omega
  simp [hF]

theorem repayWithCollateralExpanded_same_market_zero_transfer_and_close_conservation
    (addrs : ProtocolAddrs) (env next : EnvState) (req : RepayWithCollateralExpandedRequest)
    (aOut : AccountPositionState) (colMktOut debtMktOut : PoolMarketState) (settled : Int)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hSame : req.isSameMarket = true) (hClose : req.closePosition = true)
    (hFlow : repayWithCollateralExpandedFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, colMktOut, debtMktOut, settled), next)) :
    settled = min req.colAmount req.account.debt ∧
    aOut.debt = 0 ∧ aOut.debtAlt = 0 ∧ aOut.collateral = 0 ∧
    colMktOut.cash + debtMktOut.totalBorrowed - (colMktOut.totalSupplied + debtMktOut.revenue) =
      req.colMarket.cash + req.debtMarket.totalBorrowed - (req.colMarket.totalSupplied + req.debtMarket.revenue) ∧
    sumBalances req.colTokenId next.state.store addrs.fiveParties =
      sumBalances req.colTokenId env.state.store addrs.fiveParties := by
  unfold repayWithCollateralExpandedFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hColPos, hColLe, hDebtPos⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  simp only [hSame, ↓reduceIte] at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨acctFinal, colMktFinal, eMid⟩, hMid, hFlow⟩ := result_bind_ok hFlow
  simp only [hClose, ↓reduceIte] at hMid
  obtain ⟨⟨⟩, hZeroDebt, hMid⟩ := result_bind_ok hMid
  have ⟨hDZ, hDAZ⟩ := of_decide_eq_true (requireCond_eq_ok hZeroDebt)
  obtain ⟨⟨⟩, _, hMid⟩ := result_bind_ok hMid
  obtain ⟨eW, hW, hMidRet⟩ := result_bind_ok hMid
  simp only [ok.injEq, Prod.mk.injEq] at hMidRet
  obtain ⟨rfl, rfl, rfl⟩ := hMidRet
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hNodup5 := addrs.fiveParties_nodup hDist
  have hP5 : addrs.poolId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hU5 : addrs.userId ∈ addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
  have hWSum : sumBalances req.colTokenId eW.state.store addrs.fiveParties =
      sumBalances req.colTokenId e1.state.store addrs.fiveParties := by
    by_cases hWd : req.account.collateral - min req.colAmount req.account.debt > 0
    · simp only [hWd, ↓reduceIte] at hW
      obtain ⟨_, _, _, _, hSum, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.1 hW
      exact hSum addrs.fiveParties hNodup5 hP5 hU5
    · simp only [hWd, ↓reduceIte, ok.injEq] at hW; subst hW; rfl
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h2 h3
  refine ⟨rfl, hDZ, hDAZ, rfl, by dsimp only; omega, ?_⟩
  rw [sumBalances_congr fun p _ => hTailBal req.colTokenId hTok.2.1 p, hWSum,
    sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.colTokenId p]

/-! ### 3.10 Faithful 1-Stroop DeFindex Full-Exit Bounded Withdraw (`defindexWithdrawBoundedFlow`) -/

def RAY_SCALE : Int := 10^27

def unscaleSupplyHalfUp (principal supplyIndex decScale : Int) : Int :=
  ((principal * supplyIndex + RAY_SCALE / 2) / RAY_SCALE + decScale / 2) / decScale

def unscaleSupplyFloor (principal supplyIndex decScale : Int) : Int :=
  ((principal * supplyIndex) / RAY_SCALE) / decScale

/-- Two-step half-up (`views::balance`, `unscale_supply`) vs two-step floor (`pool/ops/withdraw`,
`unscale_supply_floor`) differs by at most 1 stroop: `halfUp - 1 ≤ floor ≤ halfUp`. -/
theorem unscaleSupply_one_stroop_bound (principal supplyIndex decScale : Int)
    (_hP : 0 ≤ principal) (_hSi : 0 ≤ supplyIndex) (hD : 1 ≤ decScale) :
    unscaleSupplyHalfUp principal supplyIndex decScale - 1 ≤
      unscaleSupplyFloor principal supplyIndex decScale ∧
    unscaleSupplyFloor principal supplyIndex decScale ≤
      unscaleSupplyHalfUp principal supplyIndex decScale := by
  unfold unscaleSupplyHalfUp unscaleSupplyFloor RAY_SCALE
  have hU : principal * supplyIndex / 10^27 ≤ (principal * supplyIndex + 10^27 / 2) / 10^27 ∧
      (principal * supplyIndex + 10^27 / 2) / 10^27 ≤ principal * supplyIndex / 10^27 + 1 := by omega
  generalize principal * supplyIndex / 10^27 = u0 at hU ⊢
  generalize (principal * supplyIndex + 10^27 / 2) / 10^27 = u1 at hU ⊢
  have hc : decScale ≠ 0 := by omega
  have h0 := Int.mul_ediv_add_emod u0 decScale; have h0r := Int.emod_lt_of_pos u0 (by omega : 0 < decScale)
  have h0n := Int.emod_nonneg u0 hc
  have h1 := Int.mul_ediv_add_emod (u1 + decScale / 2) decScale
  have h1r := Int.emod_lt_of_pos (u1 + decScale / 2) (by omega : 0 < decScale)
  have h1n := Int.emod_nonneg (u1 + decScale / 2) hc
  generalize u0 / decScale = q0 at h0 ⊢
  generalize (u1 + decScale / 2) / decScale = q1 at h1 ⊢
  constructor <;> by_contra hN
  · have := Int.mul_le_mul_of_nonneg_left (show q0 + 2 ≤ q1 by omega) (show (0 : Int) ≤ decScale by omega)
    rw [Int.mul_add] at this; omega
  · have := Int.mul_le_mul_of_nonneg_left (show q1 + 1 ≤ q0 by omega) (show (0 : Int) ≤ decScale by omega)
    rw [Int.mul_add] at this; omega

structure DeFindexBoundedWithdrawRequest where
  accountId : Nat
  hubId : Nat
  tokenId : Auth.ContractId
  principal : Int
  supplyIndex : Int
  decScale : Int
  requestedAmount : Int
  recipient : Auth.ContractId
  market : PoolMarketState
  account : AccountPositionState

/-- Faithful bounded `defindexWithdrawBoundedFlow`: on full exit
(`requestedAmount = unscaleSupplyHalfUp principal supplyIndex decScale`), actual resolved
payout is `unscaleSupplyFloor principal supplyIndex decScale`, satisfying
`requestedAmount - 1 ≤ actualPaid ≤ requestedAmount`. Clears `VaultAccount` on full exit. -/
def defindexWithdrawBoundedFlow (addrs : ProtocolAddrs) (vault : StellarAsset.Address)
    (env : EnvState) (req : DeFindexBoundedWithdrawRequest) :
    Result ((PoolMarketState × AccountPositionState × Bool × Int) × EnvState) := do
  let e1 ← HostBridge.requireAuth env vault
  let () ← requireCond (decide (0 ≤ req.principal ∧ 0 ≤ req.supplyIndex ∧ 1 ≤ req.decScale))
  let balHalfUp := unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale
  let balFloor := unscaleSupplyFloor req.principal req.supplyIndex req.decScale
  let isFull := decide (req.requestedAmount = balHalfUp)
  let actualPaid := if isFull then balFloor else req.requestedAmount
  let () ← requireCond (decide (0 < actualPaid ∧ actualPaid ≤ req.account.collateral ∧
    actualPaid ≤ req.market.cash ∧ req.requestedAmount ≤ balHalfUp))
  let nextMarket : PoolMarketState :=
    { req.market with cash := req.market.cash - actualPaid, totalSupplied := req.market.totalSupplied - actualPaid }
  let e2 ← invokeTransferWriteEmit e1 addrs.poolId "withdraw" [StellarAsset.intValue actualPaid]
    req.tokenId (.contract addrs.poolId) (.contract req.recipient) actualPaid
    poolMarketCodec ⟨req.hubId, req.tokenId⟩ nextMarket "pool_withdraw" (StellarAsset.intValue actualPaid)
  let nextAccount : AccountPositionState :=
    { req.account with collateral := req.account.collateral - actualPaid }
  let () ← requireCond nextAccount.isHealthyLtv
  let e3 ← storageSetOn e2 addrs.controllerId controllerAccountCodec req.accountId nextAccount
  let e4 ← if isFull then storageRemoveOn e3 addrs.defindexId vaultAccountCodec vault else ok e3
  let e5 ← emitEventOn e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue actualPaid)
  ok ((nextMarket, nextAccount, isFull, actualPaid), e5)

theorem defindexWithdrawBoundedFlow_one_stroop_and_conservation (addrs : ProtocolAddrs)
    (vault₁ vault₂ : StellarAsset.Address) (env next : EnvState)
    (req : DeFindexBoundedWithdrawRequest)
    (mOut : PoolMarketState) (aOut : AccountPositionState) (isFull : Bool) (actualPaid : Int)
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecIn : req.recipient ∈ addrs.allParties) (hVaultNe : vault₂ ≠ vault₁)
    (hFlow : defindexWithdrawBoundedFlow addrs vault₁ env req =
      ok ((mOut, aOut, isFull, actualPaid), next)) :
    0 < actualPaid ∧
    (isFull = true → req.requestedAmount - 1 ≤ actualPaid ∧ actualPaid ≤ req.requestedAmount) ∧
    (isFull = false → actualPaid = req.requestedAmount) ∧
    (isFull = true → next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₁⟩ = none) ∧
    next.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ =
      env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey vault₂⟩ ∧
    sumBalances req.tokenId next.state.store addrs.allParties =
      sumBalances req.tokenId env.state.store addrs.allParties := by
  unfold defindexWithdrawBoundedFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hScaleC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hP, hSi, hD⟩ := of_decide_eq_true (requireCond_eq_ok hScaleC)
  obtain ⟨⟨⟩, hAmtC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPaidPos, _, _, _⟩ := of_decide_eq_true (requireCond_eq_ok hAmtC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hP6 : addrs.poolId ∈ addrs.allParties := by simp [ProtocolAddrs.allParties]
  obtain ⟨_, _, _, _, h2Sum, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨e5', h5Eq, _, h5Store, _⟩ := emitEventOn_spec e4 addrs.defindexId
    [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue _)
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hKeyNe : vaultAccountCodec.encodeKey vault₂ ≠ vaultAccountCodec.encodeKey vault₁ :=
    fun hEq => hVaultNe (vaultAccountCodec_encodeKey_injective hEq)
  have hSlotPresE3 : ∀ v : StellarAsset.Address,
      e3.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ =
        env.state.store ⟨addrs.defindexId, .persistent, vaultAccountCodec.encodeKey v⟩ := fun v => by
    rw [storageSetOn_preserves_other_slots h3 _ (fun hEq => dist_DC hDist (congrArg Storage.Slot.contract hEq)),
      h2Slot _ (by simp) (fun _ hEq => hTok.2.2.2 (congrArg Storage.Slot.contract hEq).symm)
        (fun hEq => dist_DP hDist (congrArg Storage.Slot.contract hEq)),
      HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]
  have hBound := unscaleSupply_one_stroop_bound req.principal req.supplyIndex req.decScale hP hSi hD
  have hPaidPosKeep := hPaidPos
  by_cases hFull : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = true
  · simp only [hFull, ↓reduceIte] at h4
    have hReqEq := of_decide_eq_true hFull
    refine ⟨hPaidPosKeep, fun _ => by simp only [hFull, ↓reduceIte]; omega, fun hF => absurd (hFull.symm.trans hF) (by decide),
      fun _ => by rw [h5Store]; exact storageRemoveOn_clears_slot h4, ?_, ?_⟩
    · rw [h5Store, storageRemoveOn_preserves_other_slots h4 _ (fun hEqK => hKeyNe (congrArg Storage.Slot.key hEqK))]
      exact hSlotPresE3 vault₂
    · rw [h5Store, sumBalances_congr fun p _ => storageRemoveOn_preserves_sacBal hTok.2.2.2.symm h4 p,
        sumBalances_congr fun p _ => storageSetOn_preserves_sacBal hTok.2.1.symm h3 p,
        h2Sum addrs.allParties hDist hP6 hRecIn,
        sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]
  · have hFullF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = false :=
      Bool.eq_false_iff.mpr hFull
    simp only [hFullF, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4
    refine ⟨hPaidPosKeep, fun hT => absurd (hFullF.symm.trans hT) (by decide), fun _ => by simp [hFullF],
      fun hT => absurd (hFullF.symm.trans hT) (by decide), h5Store ▸ hSlotPresE3 vault₂, ?_⟩
    rw [h5Store, sumBalances_congr fun p _ => storageSetOn_preserves_sacBal hTok.2.1.symm h3 p,
      h2Sum addrs.allParties hDist hP6 hRecIn,
      sumBalances_congr fun p _ => requireAuth_preserves_sacBal h1 req.tokenId p]

/-! ### 3.11 Governance Timelock/Flag-Ratchet & Curator CapGrant/Isolation Model
(`contracts/governance/src/*`, `contracts/controller/src/config/asset.rs`, `contracts/curator/src/*`) -/

section GovernanceCuratorModel

/-- Governance delay floors & caps in ledgers (`contracts/governance/src/constants.rs`). -/
def GOV_MIN_DELAY_FLOOR : Nat := 34560
def GOV_MAX_DELAY_CAP : Nat := 241920
def GOV_SENSITIVE_DELAY_FLOOR : Nat := 120960
def GOV_RECOVERY_DELAY_FLOOR : Nat := 518400

inductive DelayTier where
  | standard
  | sensitive
  | recovery
  deriving DecidableEq, Repr

def operationDelay (minDelay : Nat) : DelayTier → Nat
  | .standard => minDelay
  | .sensitive => max minDelay GOV_SENSITIVE_DELAY_FLOOR
  | .recovery => max minDelay GOV_RECOVERY_DELAY_FLOOR

def validateDelayUpdate (newDelay : Nat) : Bool :=
  decide (GOV_MIN_DELAY_FLOOR ≤ newDelay ∧ newDelay ≤ GOV_MAX_DELAY_CAP)

theorem delayTier_monotonic (minDelay : Nat) :
    operationDelay minDelay .standard ≤ operationDelay minDelay .sensitive ∧
    operationDelay minDelay .sensitive ≤ operationDelay minDelay .recovery ∧
    (GOV_MIN_DELAY_FLOOR ≤ minDelay →
      GOV_MIN_DELAY_FLOOR ≤ operationDelay minDelay .standard ∧
      GOV_SENSITIVE_DELAY_FLOOR ≤ operationDelay minDelay .sensitive ∧
      GOV_RECOVERY_DELAY_FLOOR ≤ operationDelay minDelay .recovery) := by
  unfold operationDelay GOV_MIN_DELAY_FLOOR GOV_SENSITIVE_DELAY_FLOOR GOV_RECOVERY_DELAY_FLOOR
  refine ⟨le_max_left _ _, max_le_max_left _ (by decide), fun h => ⟨h, le_max_right _ _, le_max_right _ _⟩⟩

theorem validateDelayUpdate_floor_and_cap (newDelay : Nat)
    (hValid : validateDelayUpdate newDelay = true) :
    GOV_MIN_DELAY_FLOOR ≤ newDelay ∧ newDelay ≤ GOV_MAX_DELAY_CAP :=
  of_decide_eq_true hValid

/-- Spoke asset restriction flags (`controller/src/config/asset.rs`): `true` restricts/freezes. -/
structure AssetFlagMask where
  freezeSupply : Bool
  freezeBorrow : Bool
  freezeWithdraw : Bool
  freezeFlashloan : Bool
  deriving DecidableEq, Repr

def AssetFlagMask.ratchetLe (old new : AssetFlagMask) : Bool :=
  (!old.freezeSupply || new.freezeSupply) &&
  (!old.freezeBorrow || new.freezeBorrow) &&
  (!old.freezeWithdraw || new.freezeWithdraw) &&
  (!old.freezeFlashloan || new.freezeFlashloan)

structure AssetFlagsState where
  flags : AssetFlagMask
  epoch : Nat
  deriving DecidableEq, Repr

/-- Ratchet-only flag tightening (`set_spoke_asset_flags`): rejects no-ops or any relaxation,
and bumps `epoch`. -/
def setSpokeAssetFlags (st : AssetFlagsState) (newFlags : AssetFlagMask) : Option AssetFlagsState :=
  if newFlags ≠ st.flags ∧ st.flags.ratchetLe newFlags then
    some { flags := newFlags, epoch := st.epoch + 1 }
  else none

/-- Governance-timelocked flag relaxation (`relax_spoke_asset_flags`): requires `expectedEpoch = st.epoch`
(anti-replay) and strict change, bumping `epoch`. -/
def relaxSpokeAssetFlags (st : AssetFlagsState) (expectedEpoch : Nat)
    (newFlags : AssetFlagMask) : Option AssetFlagsState :=
  if expectedEpoch = st.epoch ∧ newFlags ≠ st.flags then
    some { flags := newFlags, epoch := st.epoch + 1 }
  else none

theorem flagRatchet_rejects_relaxation_and_bumps_epoch (st st' : AssetFlagsState)
    (newFlags : AssetFlagMask) (hSet : setSpokeAssetFlags st newFlags = some st') :
    st'.epoch = st.epoch + 1 ∧
    st.flags.ratchetLe st'.flags = true ∧
    (st.flags.freezeSupply = true → st'.flags.freezeSupply = true) ∧
    (st.flags.freezeBorrow = true → st'.flags.freezeBorrow = true) ∧
    (st.flags.freezeWithdraw = true → st'.flags.freezeWithdraw = true) ∧
    (st.flags.freezeFlashloan = true → st'.flags.freezeFlashloan = true) := by
  unfold setSpokeAssetFlags at hSet
  split at hSet
  · rename_i hCond
    simp only [Option.some.injEq] at hSet; subst hSet
    have hRat := hCond.2
    simp only [AssetFlagMask.ratchetLe, Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true'] at hRat
    refine ⟨rfl, ?_, fun h => by rcases hRat.1.1.1 with h1 | h1 <;> simp_all,
      fun h => by rcases hRat.1.1.2 with h1 | h1 <;> simp_all,
      fun h => by rcases hRat.1.2 with h1 | h1 <;> simp_all,
      fun h => by rcases hRat.2 with h1 | h1 <;> simp_all⟩
    simp [AssetFlagMask.ratchetLe, hRat]
  · cases hSet

theorem relaxFlags_epoch_anti_replay (st st' : AssetFlagsState) (expectedEpoch : Nat)
    (newFlags newFlags2 : AssetFlagMask)
    (hRelax : relaxSpokeAssetFlags st expectedEpoch newFlags = some st') :
    expectedEpoch = st.epoch ∧ st'.epoch = st.epoch + 1 ∧
    relaxSpokeAssetFlags st' expectedEpoch newFlags2 = none := by
  unfold relaxSpokeAssetFlags at hRelax
  split at hRelax
  · rename_i hCond
    simp only [Option.some.injEq] at hRelax; subst hRelax
    refine ⟨hCond.1, rfl, ?_⟩
    unfold relaxSpokeAssetFlags
    simp [hCond.1]
  · cases hRelax

/-- Immediate-tier governance ops (`contracts/governance/src/timelock/immediate.rs`):
emergency pause, supply/borrow cap lowering, or ratchet-only flag tightening. -/
inductive ImmediateOpKind where
  | setPaused (paused : Bool)
  | lowerSupplyCap (newCap : Int)
  | tightenFlags (newFlags : AssetFlagMask)
  deriving DecidableEq, Repr

structure ImmediateGovTargetState where
  paused : Bool
  supplyCap : Int
  flags : AssetFlagsState
  market : PoolMarketState
  deriving DecidableEq, Repr

def execImmediateGovOp (st : ImmediateGovTargetState) : ImmediateOpKind → Option ImmediateGovTargetState
  | .setPaused p => some { st with paused := p }
  | .lowerSupplyCap c => if 0 ≤ c ∧ c ≤ st.supplyCap then some { st with supplyCap := c } else none
  | .tightenFlags nf => (setSpokeAssetFlags st.flags nf).map fun fs' => { st with flags := fs' }

/-- No immediate governance operation moves funds, modifies pool balances/revenue, raises caps,
or relaxes spoke restriction flags. -/
theorem immediateOp_non_extraction (st st' : ImmediateGovTargetState) (op : ImmediateOpKind)
    (hExec : execImmediateGovOp st op = some st') :
    st'.market = st.market ∧
    st'.supplyCap ≤ st.supplyCap ∧
    st.flags.flags.ratchetLe st'.flags.flags = true := by
  cases op with
  | setPaused p =>
    simp only [execImmediateGovOp, Option.some.injEq] at hExec; subst hExec
    refine ⟨rfl, le_refl _, ?_⟩
    cases st.flags.flags.freezeSupply <;> cases st.flags.flags.freezeBorrow <;>
      cases st.flags.flags.freezeWithdraw <;> cases st.flags.flags.freezeFlashloan <;>
      simp [AssetFlagMask.ratchetLe]
  | lowerSupplyCap c =>
    simp only [execImmediateGovOp] at hExec
    split at hExec
    · rename_i hC; simp only [Option.some.injEq] at hExec; subst hExec
      refine ⟨rfl, hC.2, ?_⟩
      cases st.flags.flags.freezeSupply <;> cases st.flags.flags.freezeBorrow <;>
        cases st.flags.flags.freezeWithdraw <;> cases st.flags.flags.freezeFlashloan <;>
        simp [AssetFlagMask.ratchetLe]
    · cases hExec
  | tightenFlags nf =>
    simp only [execImmediateGovOp] at hExec
    cases hSet : setSpokeAssetFlags st.flags nf with
    | none => simp [hSet] at hExec
    | some fs' =>
      simp only [hSet, Option.map_some, Option.some.injEq] at hExec; subst hExec
      have hRat := flagRatchet_rejects_relaxation_and_bumps_epoch st.flags fs' nf hSet
      exact ⟨rfl, le_refl _, hRat.2.1⟩

/-- Curator bounded capability grant (`contracts/curator/src/{auth.rs,ops.rs,storage.rs}`). -/
structure CapGrant where
  grantee : Auth.ContractId
  hubId : Nat
  asset : Auth.ContractId
  maxCap : Int
  grantor : Auth.ContractId
  grantorEpoch : Nat
  deriving DecidableEq, Repr

structure CuratorState where
  registrarAdmin : Auth.ContractId
  adminEpoch : Nat
  suspended : Bool
  hubRegistrars : Nat → Option Auth.ContractId
  spokeRegistrars : Nat → Option Auth.ContractId
  capGrants : List CapGrant
  marketCaps : Nat → Auth.ContractId → Int

def CuratorState.isAuthorizedGrantor (st : CuratorState) (hubId : Nat) (who : Auth.ContractId) : Prop :=
  who = st.registrarAdmin ∨ st.hubRegistrars hubId = some who ∨ st.spokeRegistrars hubId = some who

def CuratorState.liveGrant (st : CuratorState) (g : CapGrant) : Prop :=
  st.suspended = false ∧ g ∈ st.capGrants ∧ g.grantorEpoch = st.adminEpoch ∧
    st.isAuthorizedGrantor g.hubId g.grantor

def rotateRegistrarAdmin (st : CuratorState) (caller newAdmin : Auth.ContractId) : Option CuratorState :=
  if caller = st.registrarAdmin then
    some { st with registrarAdmin := newAdmin, adminEpoch := st.adminEpoch + 1 }
  else none

def reassignHubRegistrar (st : CuratorState) (caller : Auth.ContractId) (hubId : Nat)
    (newReg : Auth.ContractId) : Option CuratorState :=
  if caller = st.registrarAdmin ∧ st.suspended = false then
    some { st with hubRegistrars := fun h => if h = hubId then some newReg else st.hubRegistrars h }
  else none

def setMarketCapByGrantee (st : CuratorState) (caller : Auth.ContractId)
    (hubId : Nat) (asset : Auth.ContractId) (newCap : Int) : Option CuratorState :=
  if _hNotSusp : st.suspended = false then
    match st.capGrants.find? (fun g =>
        decide (g.grantee = caller ∧ g.hubId = hubId ∧ g.asset = asset ∧
          g.grantorEpoch = st.adminEpoch ∧ 0 ≤ newCap ∧ newCap ≤ g.maxCap) &&
        (decide (g.grantor = st.registrarAdmin) ||
          decide (st.hubRegistrars g.hubId = some g.grantor) ||
          decide (st.spokeRegistrars g.hubId = some g.grantor))) with
    | some _ => some { st with marketCaps := fun h a => if h = hubId ∧ a = asset then newCap else st.marketCaps h a }
    | none => none
  else none

theorem curator_capGrant_bounds_and_foreign_isolation (st st' : CuratorState)
    (caller : Auth.ContractId) (hubId : Nat) (asset : Auth.ContractId) (newCap : Int)
    (hSet : setMarketCapByGrantee st caller hubId asset newCap = some st') :
    st.suspended = false ∧
    (∃ g ∈ st.capGrants, st.liveGrant g ∧ g.grantee = caller ∧ g.hubId = hubId ∧
      g.asset = asset ∧ 0 ≤ newCap ∧ newCap ≤ g.maxCap) ∧
    (∀ h a, (h ≠ hubId ∨ a ≠ asset) → st'.marketCaps h a = st.marketCaps h a) := by
  unfold setMarketCapByGrantee at hSet
  split at hSet
  · rename_i hNotSusp
    split at hSet
    · rename_i g hFind
      simp only [Option.some.injEq] at hSet; subst hSet
      have hMem := List.mem_of_find?_eq_some hFind
      have hPred := of_decide_eq_true (by
        have hp := List.find?_some hFind
        simp only [Bool.and_eq_true] at hp
        exact hp.1)
      have hAuth : st.isAuthorizedGrantor g.hubId g.grantor := by
        have hp := List.find?_some hFind
        simp only [Bool.and_eq_true, Bool.or_eq_true] at hp
        rcases hp.2 with (hA | hA) | hA
        · exact Or.inl (of_decide_eq_true hA)
        · exact Or.inr (Or.inl (of_decide_eq_true hA))
        · exact Or.inr (Or.inr (of_decide_eq_true hA))
      refine ⟨hNotSusp, ⟨g, hMem, ⟨hNotSusp, hMem, hPred.2.2.2.1, hAuth⟩,
        hPred.1, hPred.2.1, hPred.2.2.1, hPred.2.2.2.2.1, hPred.2.2.2.2.2⟩, fun h a hNe => ?_⟩
      simp only [ite_eq_right_iff]
      intro ⟨rfl, rfl⟩; rcases hNe with hN | hN <;> exact absurd rfl hN
    · cases hSet
  · cases hSet

theorem curator_suspension_blocks_grantee (st : CuratorState) (caller : Auth.ContractId)
    (hubId : Nat) (asset : Auth.ContractId) (newCap : Int)
    (hSusp : st.suspended = true) :
    setMarketCapByGrantee st caller hubId asset newCap = none := by
  unfold setMarketCapByGrantee; simp [hSusp]

theorem curator_admin_epoch_invalidates_prior_grants (st stRot : CuratorState)
    (caller newAdmin gCaller : Auth.ContractId) (hubId : Nat) (asset : Auth.ContractId) (newCap : Int)
    (hPriorOnly : ∀ g ∈ st.capGrants, g.grantorEpoch ≤ st.adminEpoch)
    (hRot : rotateRegistrarAdmin st caller newAdmin = some stRot) :
    setMarketCapByGrantee stRot gCaller hubId asset newCap = none := by
  unfold rotateRegistrarAdmin at hRot
  split at hRot
  · simp only [Option.some.injEq] at hRot; subst hRot
    unfold setMarketCapByGrantee
    split
    · split
      · rename_i g hFind
        exfalso
        have hMem := List.mem_of_find?_eq_some hFind
        have hPred := List.find?_some hFind
        simp only [Bool.and_eq_true, decide_eq_true_eq] at hPred
        have hLe := hPriorOnly g hMem
        omega
      · rfl
    · rfl
  · cases hRot

theorem curator_hub_reassign_invalidates_old_grantor (st stRe : CuratorState)
    (caller newReg oldReg gCaller : Auth.ContractId) (hubId : Nat) (asset : Auth.ContractId) (newCap : Int)
    (hRe : reassignHubRegistrar st caller hubId newReg = some stRe)
    (hNeAdmin : oldReg ≠ st.registrarAdmin) (hNeReg : oldReg ≠ newReg)
    (hNoSpoke : st.spokeRegistrars hubId ≠ some oldReg)
    (hAllFromOld : ∀ g ∈ st.capGrants, g.hubId = hubId → g.grantor = oldReg) :
    setMarketCapByGrantee stRe gCaller hubId asset newCap = none := by
  unfold reassignHubRegistrar at hRe
  split at hRe
  · simp only [Option.some.injEq] at hRe; subst hRe
    unfold setMarketCapByGrantee
    split
    · split
      · rename_i g hFind
        exfalso
        have hMem := List.mem_of_find?_eq_some hFind
        have hPred := List.find?_some hFind
        simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hPred
        have hHub : g.hubId = hubId := hPred.1.2.1
        have hOld : g.grantor = oldReg := hAllFromOld g hMem hHub
        rcases hPred.2 with (hA | hA) | hA
        · exact hNeAdmin (hOld ▸ hA)
        · simp [hHub, hOld] at hA; exact hNeReg hA.symm
        · exact hNoSpoke (hHub ▸ hOld ▸ hA)
      · rfl
    · rfl
  · cases hRe

end GovernanceCuratorModel

end Strategies

/-! ## 3.12 Master Multi-Step `NoExternalDrain` Induction Theorem -/

section MasterNoExternalDrain

private theorem controllerAccountCodec_encodeKey_ne {a b : Nat}
    (ha : a < 2^64) (hb : b < 2^64) (hne : a ≠ b) :
    controllerAccountCodec.encodeKey a ≠ controllerAccountCodec.encodeKey b := fun h => by
  simp only [controllerAccountCodec, RuntimeVal.vector.injEq, List.cons.injEq, true_and,
    RuntimeVal.u64.injEq, and_true] at h
  have := congrArg BitVec.toNat h
  rw [BitVec.toNat_ofNat, BitVec.toNat_ofNat, Nat.mod_eq_of_lt ha, Nat.mod_eq_of_lt hb] at this
  exact hne this

private theorem slot_ne_of_contract_ne {slot : Storage.Slot Auth.ContractId RuntimeVal}
    {tok c : Auth.ContractId} {d : Storage.Durability} {k : RuntimeVal}
    (hC : slot.contract = tok) (hNe : tok ≠ c) : slot ≠ ⟨c, d, k⟩ :=
  fun h => hNe (hC.symm.trans (congrArg Storage.Slot.contract h))

private theorem other_bals_of_slot1 {addrs : ProtocolAddrs} {e1 e2 : EnvState} {tok : Auth.ContractId}
    (hSlot : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability = .persistent → slot.contract = tok → e2.state.store slot = e1.state.store slot) :
    sacBalOf tok e2.state.store addrs.poolId = sacBalOf tok e1.state.store addrs.poolId ∧
    sacBalOf tok e2.state.store addrs.swapAggregatorId = sacBalOf tok e1.state.store addrs.swapAggregatorId ∧
    sacBalOf tok e2.state.store addrs.controllerId = sacBalOf tok e1.state.store addrs.controllerId :=
  ⟨sacBalOf_eq_of_slot_eq (hSlot _ rfl rfl), sacBalOf_eq_of_slot_eq (hSlot _ rfl rfl),
   sacBalOf_eq_of_slot_eq (hSlot _ rfl rfl)⟩

private theorem controllerRepay_ctrl_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : RepayRequest}
    {mOut : PoolMarketState} {aOut : AccountPositionState} {refund : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerRepayFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut, refund), next)) :
    sacBalOf req.tokenId next.state.store addrs.controllerId = sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId = sacBalOf req.tokenId env.state.store addrs.swapAggregatorId := by
  unfold controllerRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h3Diff, _, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.1 h3
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h4 h5
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  have h3Eff := h3Diff (dist_UP hDist).symm
  exact ⟨by rw [hTailBal req.tokenId hTok.2.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_PC hDist).symm, requireAuth_preserves_sacBal h1],
    by rw [hTailBal req.tokenId hTok.2.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
      requireAuth_preserves_sacBal h1]⟩

private theorem controllerSupply_router_bal {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SupplyRequest} {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerSupplyFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenId env.state.store addrs.swapAggregatorId := by
  unfold controllerSupplyFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, h3Tok, _⟩ := invokeWriteEmit_spec h3
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h4 h5
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  rw [hTailBal req.tokenId hTok.2.1 addrs.swapAggregatorId, h3Tok req.tokenId hTok.1 addrs.swapAggregatorId,
    h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
    requireAuth_preserves_sacBal h1]

private theorem controllerLiquidate_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : LiquidateRequest}
    {aOut : AccountPositionState} {seizedNet protFee : Int} {socialized : Bool}
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId) (hTokDiff : req.colTokenId ≠ req.debtTokenId)
    (hNoCollapse : isSocializableBadDebt
      (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
      (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = false)
    (hFlow : controllerLiquidateFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, seizedNet, protFee, socialized), next)) :
    0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧ aOut.collateralAlt = req.account.collateralAlt ∧
    aOut.debtAlt = req.account.debtAlt ∧ 0 ≤ req.protocolFee ∧
    req.seizedNet ≤ req.colMarket.cash ∧ req.seizedNet + req.protocolFee = req.seizedGross ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId = sacBalOf req.debtTokenId env.state.store addrs.poolId + req.netRepay ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId = sacBalOf req.colTokenId env.state.store addrs.poolId - req.seizedNet ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId = sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId = sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId = sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId = sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId := by
  have hSpec := controllerLiquidateFlow_conservation_and_isolation addrs env next req aOut seizedNet protFee socialized
    hDist hDebtTok hColTok hTokDiff.symm hFlow
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hSeizCash, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hSocF : decide (req.account.debt - req.netRepay > 0 ∧
      assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals >
        assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ∧
      assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD) = false := by
    simp only [decide_eq_false_iff_not]; intro h
    have hT : isSocializableBadDebt (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = true :=
      decide_eq_true ⟨h.2.1, h.2.2⟩
    rw [hT] at hNoCollapse; cases hNoCollapse
  simp only [hSocF, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5; obtain ⟨rfl, rfl⟩ := h5
  obtain ⟨_, _, _, h3Diff, _, h3Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, _, _, h4Diff, _, h4Other, _, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h4
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h6 h7
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  have h3Eff := h3Diff (dist_UP hDist).symm; have h4Eff := h4Diff (dist_UP hDist).symm
  refine ⟨by omega, by omega, rfl, rfl, hSpec.2.2.2.2.2.2.2.2.2.1,
    of_decide_eq_true (requireCond_eq_ok hSeizCash), req.seizedNet_add_protocolFee, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.poolId, h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.poolId,
      h3Eff.1, h2Eff.2.1, requireAuth_preserves_sacBal h1]; omega
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.poolId, h4Eff.1, h3Other req.colTokenId hTokDiff hColTok.1 addrs.poolId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.poolId, requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.controllerId, h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_PC hDist).symm, requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.controllerId,
      h4Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h3Other req.colTokenId hTokDiff hColTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.controllerId, requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.swapAggregatorId,
      h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.swapAggregatorId,
      h4Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h3Other req.colTokenId hTokDiff hColTok.1 addrs.swapAggregatorId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.swapAggregatorId, requireAuth_preserves_sacBal h1]

private theorem swapLeg_pool_and_router_bals {addrs : ProtocolAddrs} {env next : EnvState}
    {tokenIn tokenOut : Auth.ContractId} {amountIn minOut amountOut : Int}
    {feeBps : Nat} {prevFeeAccrued swapFee outAmt : Int}
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs tokenOut) (hTokNe : tokenIn ≠ tokenOut)
    (hLeg : swapLeg addrs env tokenIn tokenOut amountIn minOut amountOut feeBps prevFeeAccrued = ok ((swapFee, outAmt), next)) :
    sacBalOf tokenIn next.state.store addrs.swapAggregatorId =
      sacBalOf tokenIn env.state.store addrs.swapAggregatorId + (amountIn - swapFee) ∧
    sacBalOf tokenOut next.state.store addrs.swapAggregatorId =
      sacBalOf tokenOut env.state.store addrs.swapAggregatorId - outAmt ∧
    sacBalOf tokenIn next.state.store addrs.poolId = sacBalOf tokenIn env.state.store addrs.poolId ∧
    sacBalOf tokenOut next.state.store addrs.poolId = sacBalOf tokenOut env.state.store addrs.poolId := by
  unfold swapLeg at hLeg
  obtain ⟨e1, hG, hExec⟩ := result_bind_ok hLeg; obtain ⟨_, hGStore, _⟩ := addInvokerTransferGrant_ok hG
  unfold mockSwapAggregatorExecute at hExec
  obtain ⟨⟨⟩, _, hExec⟩ := result_bind_ok hExec; obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody at hRun
  simp only [Bool.false_eq_true, ↓reduceIte] at hRun
  obtain ⟨⟨⟩, st1, hT1, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, st2, hT2, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, st3, hSet, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, st4, hSlip, hRun⟩ := exceptState_bind_ok hRun
  have hSlipOk : ¬ amountOut < minOut := fun hLt => by
    simp only [hLt, ↓reduceIte, throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk] at hSlip
    cases (Prod.mk.inj hSlip).1
  have hSlipEq : st3 = st4 := by
    simp only [hSlipOk, ↓reduceIte, Pure.pure, ExceptT.pure, ExceptT.run] at hSlip; exact (Prod.mk.inj hSlip).2
  subst hSlipEq
  obtain ⟨⟨⟩, st5, hT3, hRun⟩ := exceptState_bind_ok hRun; obtain ⟨⟨⟩, st6, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hSt5 := (Prod.mk.inj hEv).2; have hCh : st6 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hSt5
  have hEff1 := (nestedSacTransfer_balance_effect hT1).2.2 (dist_CSw hDist)
  have hEff2 := (nestedSacTransfer_balance_effect hT2).2.2 (dist_SwFr hDist)
  have hEff3 := (nestedSacTransfer_balance_effect hT3).2.2 (dist_CSw hDist).symm
  have hSetBal : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok st3.store p = sacBalOf tok st2.store p :=
    fun tok hT p => sacBalOf_eq_of_slot_eq ((nestedStorageSet_elim hSet).2 _ (fun hEq => hT.2.2.1 (congrArg Storage.Slot.contract hEq)))
  refine ⟨?_, ?_, ?_, ?_⟩
  · dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hTokNe hT3 addrs.swapAggregatorId,
      hSetBal tokenIn hTokIn addrs.swapAggregatorId, hEff2.1, hEff1.2.1]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]; omega
  · dsimp only [LedgerState.popAuthFrame]
    rw [hEff3.1, hSetBal tokenOut hTokOut addrs.swapAggregatorId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT2 addrs.swapAggregatorId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT1 addrs.swapAggregatorId]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]
  · dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hTokNe hT3 addrs.poolId, hSetBal tokenIn hTokIn addrs.poolId,
      hEff2.2.2 addrs.poolId (dist_pairs hDist).2.1.2.1 (dist_pairs hDist).2.1.2.2.1,
      hEff1.2.2 addrs.poolId (dist_PC hDist) (dist_pairs hDist).2.1.2.1]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]
  · dsimp only [LedgerState.popAuthFrame]
    rw [hEff3.2.2 addrs.poolId (dist_pairs hDist).2.1.2.1 (dist_PC hDist), hSetBal tokenOut hTokOut addrs.poolId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT2 addrs.poolId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT1 addrs.poolId]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]

private theorem poolOutSwap_pool_router_bals {addrs : ProtocolAddrs} {e1 e2 e4 : EnvState}
    {poolFunc topic : String} {args : List RuntimeVal} {key : MarketKey} {nextMkt : PoolMarketState}
    {evData : RuntimeVal} {tokIn tokOut : Auth.ContractId} {amtIn minOut amountOut : Int}
    {feeBps : Nat} {prevFee sf out : Int}
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs tokIn)
    (hTokOut : TokenDisjointFromContracts addrs tokOut) (hTokNe : tokIn ≠ tokOut)
    (hTr : invokeTransferWriteEmit e1 addrs.poolId poolFunc args tokIn (.contract addrs.poolId)
      (.contract addrs.controllerId) amtIn poolMarketCodec key nextMkt topic evData = ok e2)
    (hSw : swapLeg addrs e2 tokIn tokOut amtIn minOut amountOut feeBps prevFee = ok ((sf, out), e4)) :
    0 < amountOut ∧ out = amountOut ∧ 0 ≤ sf ∧ sf ≤ amtIn ∧
    sacBalOf tokIn e4.state.store addrs.poolId = sacBalOf tokIn e1.state.store addrs.poolId - amtIn ∧
    sacBalOf tokOut e4.state.store addrs.poolId = sacBalOf tokOut e1.state.store addrs.poolId ∧
    sacBalOf tokIn e4.state.store addrs.swapAggregatorId = sacBalOf tokIn e1.state.store addrs.swapAggregatorId + (amtIn - sf) ∧
    sacBalOf tokOut e4.state.store addrs.swapAggregatorId = sacBalOf tokOut e1.state.store addrs.swapAggregatorId - amountOut := by
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hTokIn.1 hTr
  have h2Eff := h2Diff (dist_PC hDist)
  obtain ⟨_, hMinPos, hSlip, rfl, hSfNN, hSfLe, _, _, _, _, _⟩ := swapLeg_spec hDist hTokIn hTokOut hTokNe hSw
  obtain ⟨hSwIn, hSwOut, hSwPoolIn, hSwPoolOut⟩ := swapLeg_pool_and_router_bals hDist hTokIn hTokOut hTokNe hSw
  refine ⟨by omega, rfl, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hSwPoolIn, h2Eff.1]
  · rw [hSwPoolOut, h2Other tokOut hTokNe.symm hTokOut.1 addrs.poolId]
  · rw [hSwIn, h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_CSw hDist).symm]
  · rw [hSwOut, h2Other tokOut hTokNe.symm hTokOut.1 addrs.swapAggregatorId]

structure ProtocolState where
  addrs : ProtocolAddrs
  hubId : Nat
  tokens : List Auth.ContractId
  env : EnvState
  markets : Auth.ContractId → PoolMarketState
  accounts : Nat → AccountPositionState
  routerReserved : Auth.ContractId → Int
  preExistingCtrl : Auth.ContractId → Int

def GlobalSolvencyInv (st : ProtocolState) : Prop :=
  st.addrs.Distinct ∧
  st.tokens.Nodup ∧
  (∀ tok ∈ st.tokens, TokenDisjointFromContracts st.addrs tok) ∧
  (∀ tok ∈ st.tokens,
    0 ≤ (st.markets tok).cash ∧
    (st.markets tok).cash ≤ sacBalOf tok st.env.state.store st.addrs.poolId ∧
    0 ≤ (st.markets tok).revenue ∧
    (st.markets tok).totalSupplied + (st.markets tok).revenue ≤
      (st.markets tok).cash + (st.markets tok).totalBorrowed) ∧
  (∀ tok ∈ st.tokens,
    0 ≤ st.routerReserved tok ∧
    st.routerReserved tok ≤ sacBalOf tok st.env.state.store st.addrs.swapAggregatorId) ∧
  (∀ tok ∈ st.tokens,
    st.preExistingCtrl tok ≤ sacBalOf tok st.env.state.store st.addrs.controllerId) ∧
  (∀ aid,
    0 ≤ (st.accounts aid).collateral ∧ 0 ≤ (st.accounts aid).debt ∧
    0 ≤ (st.accounts aid).collateralAlt ∧ 0 ≤ (st.accounts aid).debtAlt)

inductive ProtocolStep where
  | supply (req : SupplyRequest)
  | borrow (caller : StellarAsset.Address) (req : BorrowRequest)
  | withdraw (caller : StellarAsset.Address) (req : WithdrawRequest)
  | repay (req : RepayRequest)
  | liquidate (req : LiquidateRequest)
  | flash_loan (caller : StellarAsset.Address) (req : PoolFlashLoanRequest)
  | flash_position (req : FlashPositionRequest)
  | multiply (req : MultiplyRequest)
  | repay_with_collateral (req : RepayWithCollateralRequest)
  | swap_collateral (caller : StellarAsset.Address) (req : SwapCollateralRequest)
  | swap_debt (req : SwapDebtRequest)
  | migrate_blend (caller : StellarAsset.Address) (req : MigrateBlendRequest)
  | swap_aggregator (req : SwapRequest)
  | defindex_deposit (req : DeFindexDepositRequest)
  | defindex_withdraw (vault : StellarAsset.Address) (req : DeFindexBoundedWithdrawRequest)

def ProtocolStep.touchesAccount (aid : Nat) : ProtocolStep → Bool
  | .supply req => decide (req.accountId = aid)
  | .borrow _ req => decide (req.accountId = aid)
  | .withdraw _ req => decide (req.accountId = aid)
  | .repay req => decide (req.accountId = aid)
  | .liquidate req => decide (req.accountId = aid)
  | .flash_loan _ _ => false
  | .flash_position req => decide (req.accountId = aid)
  | .multiply req => decide (req.accountId = aid)
  | .repay_with_collateral req => decide (req.accountId = aid)
  | .swap_collateral _ req => decide (req.accountId = aid)
  | .swap_debt req => decide (req.accountId = aid)
  | .migrate_blend _ req => decide (req.accountId = aid)
  | .swap_aggregator _ => false
  | .defindex_deposit req => decide (req.accountId = aid)
  | .defindex_withdraw _ req => decide (req.accountId = aid)

private def updateFn {α : Type} [DecidableEq α] {β : Type} (f : α → β) (k : α) (v : β) : α → β :=
  fun x => if x = k then v else f x

private def updateMarketsPairs (f : Auth.ContractId → PoolMarketState) :
    List (Auth.ContractId × PoolMarketState) → (Auth.ContractId → PoolMarketState)
  | [] => f
  | (k, m) :: rest => updateMarketsPairs (updateFn f k m) rest

def stepProtocol (st : ProtocolState) : ProtocolStep → Result ProtocolState
  | .supply req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId))
    let ((mOut, aOut), nextEnv) ← controllerSupplyFlow st.addrs (.contract st.addrs.userId) st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .borrow caller req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId ∧
      req.recipient ≠ st.addrs.poolId ∧ req.recipient ≠ st.addrs.controllerId ∧
      req.recipient ≠ st.addrs.swapAggregatorId ∧ req.recipient ∈ st.addrs.fiveParties))
    let ((mOut, aOut), nextEnv) ← controllerBorrowFlow st.addrs caller st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .withdraw caller req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId ∧
      req.recipient ≠ st.addrs.poolId ∧ req.recipient ≠ st.addrs.controllerId ∧
      req.recipient ≠ st.addrs.swapAggregatorId ∧ req.recipient ∈ st.addrs.fiveParties))
    let ((mOut, aOut), nextEnv) ← controllerWithdrawFlow st.addrs caller st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .repay req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId))
    let ((mOut, aOut, _), nextEnv) ← controllerRepayFlow st.addrs (.contract st.addrs.userId) st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .liquidate req => do
    let () ← requireCond (decide (req.colTokenId ∈ st.tokens ∧ req.debtTokenId ∈ st.tokens ∧
      req.colTokenId ≠ req.debtTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.debtMarket = st.markets req.debtTokenId ∧ req.colMarket = st.markets req.colTokenId ∧
      req.account = st.accounts req.accountId) &&
      !isSocializableBadDebt
        (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals))
    let ((aOut, _, _, _), nextEnv) ← controllerLiquidateFlow st.addrs (.contract st.addrs.userId) st.env req
    let debtMktOut := { req.debtMarket with
      cash := req.debtMarket.cash + req.netRepay
      totalBorrowed := req.debtMarket.totalBorrowed - req.netRepay }
    let colMktOut := { req.colMarket with
      cash := req.colMarket.cash - req.seizedNet
      totalSupplied := req.colMarket.totalSupplied - req.seizedGross
      revenue := req.colMarket.revenue + req.protocolFee }
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.debtTokenId debtMktOut) req.colTokenId colMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .flash_loan caller req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.market = st.markets req.tokenId ∧
      req.receiverId ≠ st.addrs.controllerId ∧ req.receiverId ≠ st.addrs.swapAggregatorId ∧
      req.receiverId ∈ st.addrs.fiveParties))
    let ((mOut, _), nextEnv) ← poolFlashLoanFlow st.addrs caller st.env req
    ok { st with env := nextEnv, markets := updateFn st.markets req.tokenId mOut }
  | .flash_position req => do
    let () ← requireCond (decide (req.debtTokenId ∈ st.tokens ∧ req.colTokenId ∈ st.tokens ∧
      req.debtTokenId ≠ req.colTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.debtMarket = st.markets req.debtTokenId ∧ req.colMarket = st.markets req.colTokenId ∧
      req.account = st.accounts req.accountId ∧
      req.receiverId ≠ st.addrs.swapAggregatorId ∧ req.receiverId ∈ st.addrs.fiveParties))
    let ((aOut, debtMktOut, colMktOut, _, _), nextEnv) ← flashPositionFlow st.addrs (.contract st.addrs.userId) st.env req
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.debtTokenId debtMktOut) req.colTokenId colMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .multiply req => do
    let () ← requireCond (decide (req.debtTokenId ∈ st.tokens ∧ req.colTokenId ∈ st.tokens ∧
      req.debtTokenId ≠ req.colTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.debtMarket = st.markets req.debtTokenId ∧ req.colMarket = st.markets req.colTokenId ∧
      req.account = st.accounts req.accountId ∧
      st.routerReserved req.colTokenId + req.swappedColOut ≤
        sacBalOf req.colTokenId st.env.state.store st.addrs.swapAggregatorId))
    let ((aOut, _, _), nextEnv) ← multiplyFlow st.addrs (.contract st.addrs.userId) st.env req
    let borrowedNet := req.debtAmount - req.strategyFee
    let debtMktOut := { req.debtMarket with
      cash := req.debtMarket.cash - borrowedNet
      totalBorrowed := req.debtMarket.totalBorrowed + req.debtAmount
      revenue := req.debtMarket.revenue + req.strategyFee }
    let colMktOut := { req.colMarket with
      cash := req.colMarket.cash + (req.initialCol + req.swappedColOut)
      totalSupplied := req.colMarket.totalSupplied + (req.initialCol + req.swappedColOut) }
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.debtTokenId debtMktOut) req.colTokenId colMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .repay_with_collateral req => do
    let () ← requireCond (decide (req.colTokenId ∈ st.tokens ∧ req.debtTokenId ∈ st.tokens ∧
      req.colTokenId ≠ req.debtTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.colMarket = st.markets req.colTokenId ∧ req.debtMarket = st.markets req.debtTokenId ∧
      req.account = st.accounts req.accountId ∧
      st.routerReserved req.debtTokenId + req.swappedDebtOut ≤
        sacBalOf req.debtTokenId st.env.state.store st.addrs.swapAggregatorId))
    let ((aOut, _, _), nextEnv) ← repayWithCollateralFlow st.addrs (.contract st.addrs.userId) st.env req
    let colMktOut := { req.colMarket with
      cash := req.colMarket.cash - req.colAmount
      totalSupplied := req.colMarket.totalSupplied - req.colAmount }
    let netRepay := min req.swappedDebtOut req.account.debt
    let debtMktOut := { req.debtMarket with
      cash := req.debtMarket.cash + netRepay
      totalBorrowed := req.debtMarket.totalBorrowed - netRepay }
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.colTokenId colMktOut) req.debtTokenId debtMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .swap_collateral caller req => do
    let () ← requireCond (decide (req.oldColTokenId ∈ st.tokens ∧ req.newColTokenId ∈ st.tokens ∧
      req.oldColTokenId ≠ req.newColTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.oldColMarket = st.markets req.oldColTokenId ∧ req.newColMarket = st.markets req.newColTokenId ∧
      req.account = st.accounts req.accountId ∧
      st.routerReserved req.newColTokenId + req.swappedNewColOut ≤
        sacBalOf req.newColTokenId st.env.state.store st.addrs.swapAggregatorId))
    let ((aOut, _, _), nextEnv) ← swapCollateralFlow st.addrs caller st.env req
    let oldMktOut := { req.oldColMarket with
      cash := req.oldColMarket.cash - req.fromAmount
      totalSupplied := req.oldColMarket.totalSupplied - req.fromAmount }
    let newMktOut := { req.newColMarket with
      cash := req.newColMarket.cash + req.swappedNewColOut
      totalSupplied := req.newColMarket.totalSupplied + req.swappedNewColOut }
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.oldColTokenId oldMktOut) req.newColTokenId newMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .swap_debt req => do
    let () ← requireCond (decide (req.oldDebtTokenId ∈ st.tokens ∧ req.newDebtTokenId ∈ st.tokens ∧
      req.oldDebtTokenId ≠ req.newDebtTokenId ∧ req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.oldDebtMarket = st.markets req.oldDebtTokenId ∧ req.newDebtMarket = st.markets req.newDebtTokenId ∧
      req.account = st.accounts req.accountId ∧
      st.routerReserved req.oldDebtTokenId + req.swappedOldDebtOut ≤
        sacBalOf req.oldDebtTokenId st.env.state.store st.addrs.swapAggregatorId))
    let ((aOut, _, _), nextEnv) ← swapDebtFlow st.addrs (.contract st.addrs.userId) st.env req
    let borrowedNet := req.newDebtAmount - req.strategyFee
    let newMktOut := { req.newDebtMarket with
      cash := req.newDebtMarket.cash - borrowedNet
      totalBorrowed := req.newDebtMarket.totalBorrowed + req.newDebtAmount
      revenue := req.newDebtMarket.revenue + req.strategyFee }
    let netRepay := min req.swappedOldDebtOut req.account.debt
    let oldMktOut := { req.oldDebtMarket with
      cash := req.oldDebtMarket.cash + netRepay
      totalBorrowed := req.oldDebtMarket.totalBorrowed - netRepay }
    ok { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets req.newDebtTokenId newMktOut) req.oldDebtTokenId oldMktOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .migrate_blend caller req => do
    let () ← requireCond (decide (req.hubId = st.hubId ∧ req.accountId < 2^64 ∧
      req.account = st.accounts req.accountId ∧
      req.blendPoolId ≠ st.addrs.swapAggregatorId ∧
      (∀ d ∈ req.debtLegs, d.tokenId ∈ st.tokens ∧ d.tokenId ≠ req.blendPoolId ∧ d.market = st.markets d.tokenId) ∧
      (∀ w ∈ req.withdrawLegs, w.tokenId ∈ st.tokens ∧ w.tokenId ≠ req.blendPoolId ∧ w.market = st.markets w.tokenId) ∧
      ((req.debtLegs.map (·.tokenId)) ++ (req.withdrawLegs.map (·.tokenId))).Nodup))
    let ((aOut, debtMkts, colMkts), nextEnv) ← migrateBlendFlow st.addrs caller st.env req
    let debtPairs := (req.debtLegs.map (·.tokenId)).zip debtMkts
    let colPairs := (req.withdrawLegs.map (·.tokenId)).zip colMkts
    ok { st with
      env := nextEnv
      markets := updateMarketsPairs (updateMarketsPairs st.markets debtPairs) colPairs
      accounts := updateFn st.accounts req.accountId aOut }
  | .swap_aggregator req => do
    let () ← requireCond (decide (req.tokenIn ∈ st.tokens ∧ req.tokenOut ∈ st.tokens ∧
      req.trader ≠ st.addrs.poolId ∧ req.trader ≠ st.addrs.controllerId ∧
      req.recipient ≠ st.addrs.poolId ∧ req.recipient ≠ st.addrs.controllerId ∧
      req.venueId ≠ st.addrs.poolId ∧ req.venueId ≠ st.addrs.controllerId ∧
      req.trader ∈ st.addrs.allParties ∧ req.recipient ∈ st.addrs.allParties ∧
      req.venueId ∈ st.addrs.allParties ∧
      req.prevReservedTotal = st.routerReserved req.tokenOut))
    let ((staticFee, refFee, _), nextEnv) ← swapAggregatorReserveExecute st.addrs st.env req
    ok { st with
      env := nextEnv
      routerReserved := updateFn st.routerReserved req.tokenOut (st.routerReserved req.tokenOut + staticFee + refFee) }
  | .defindex_deposit req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId))
    let ((mOut, aOut), nextEnv) ← defindexDepositFlow st.addrs (.contract st.addrs.userId) st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }
  | .defindex_withdraw vault req => do
    let () ← requireCond (decide (req.tokenId ∈ st.tokens ∧ req.hubId = st.hubId ∧
      req.accountId < 2^64 ∧ req.market = st.markets req.tokenId ∧ req.account = st.accounts req.accountId ∧
      req.recipient ≠ st.addrs.poolId ∧ req.recipient ≠ st.addrs.controllerId ∧
      req.recipient ≠ st.addrs.swapAggregatorId ∧ req.recipient ∈ st.addrs.allParties))
    let ((mOut, aOut, _, _), nextEnv) ← defindexWithdrawBoundedFlow st.addrs vault st.env req
    ok { st with
      env := nextEnv
      markets := updateFn st.markets req.tokenId mOut
      accounts := updateFn st.accounts req.accountId aOut }

def runProtocolTrace (st : ProtocolState) : List ProtocolStep → Result ProtocolState
  | [] => ok st
  | s :: rest => do
    let st1 ← stepProtocol st s
    runProtocolTrace st1 rest

private theorem flashPositionFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : FlashPositionRequest}
    {aOut : AccountPositionState} {debtMktOut colMktOut : PoolMarketState} {colDeposit fee : Int}
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId) (hTokDiff : req.debtTokenId ≠ req.colTokenId)
    (hRecvS : req.receiverId ≠ addrs.swapAggregatorId)
    (hFlow : flashPositionFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, debtMktOut, colMktOut, colDeposit, fee), next)) :
    sacBalOf req.debtTokenId next.state.store addrs.poolId = sacBalOf req.debtTokenId env.state.store addrs.poolId - req.amount ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId = sacBalOf req.colTokenId env.state.store addrs.poolId + colDeposit ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId = sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId = sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId := by
  unfold flashPositionFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCB := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCB
  have ⟨_, _, hRP, hRC, _, _, _⟩ := of_decide_eq_true hCB.2
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨resCb, hCb, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist); have h3Eff := (sacTransferOn_balance_effect h3).2.2 hRC.symm
  obtain ⟨_, hCbDebt, _, _⟩ := flashPositionCallback_spec hRC hCb
  obtain ⟨childSt, _, hCbRun, hCbSt⟩ := HostBridge.invokeContract_elim hCb
  obtain ⟨⟨⟩, stTr, hCbTr, hCbPure⟩ := exceptState_bind_ok hCbRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hCbPure
  have hChEq : stTr = childSt := (Prod.mk.inj hCbPure).2; subst hChEq
  have hCbEff := (nestedSacTransfer_balance_effect hCbTr).2.2 hRC
  have hCbColBal : ∀ p, p ≠ req.receiverId → p ≠ addrs.controllerId →
      sacBalOf req.colTokenId resCb.2.state.store p = sacBalOf req.colTokenId e3.state.store p := by
    intro p hpR hpC; rw [hCbSt]; exact hCbEff.2.2 p hpR hpC
  have h5Eff := (sacTransferOn_balance_effect h5).2.2 (dist_PC hDist).symm
  obtain ⟨_, _, h6Tok, _⟩ := invokeWriteEmit_spec h6
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm; have hSwNeCtrl := (dist_CSw hDist).symm
  have hTail : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok e8.state.store p = sacBalOf tok e5.state.store p := by
    intro tok hT p
    obtain ⟨e8', h8Eq, _, h8Store, _⟩ :=
      emitEventOn_spec e7 addrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
    rw [h8Eq] at h8; simp only [ok.injEq] at h8; subst e8'
    rw [h8Store, storageSetOn_preserves_sacBal hT.2.1.symm h7 p, h6Tok tok hT.1 p]
  refine ⟨?_, ?_, ?_, ?_⟩
  · rw [hTail req.debtTokenId hDebtTok addrs.poolId, sacTransferOn_preserves_other_token hTokDiff h5 addrs.poolId,
      hCbDebt hTokDiff addrs.poolId, h3Eff.2.2 addrs.poolId (dist_PC hDist) hRP.symm, h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hTail req.colTokenId hColTok addrs.poolId, h5Eff.2.1, hCbColBal addrs.poolId hRP.symm (dist_PC hDist),
      sacTransferOn_preserves_other_token hTokDiff.symm h3 addrs.poolId,
      h2Other req.colTokenId hTokDiff.symm hColTok.1 addrs.poolId, requireAuth_preserves_sacBal h1]
  · rw [hTail req.debtTokenId hDebtTok addrs.swapAggregatorId,
      sacTransferOn_preserves_other_token hTokDiff h5 addrs.swapAggregatorId, hCbDebt hTokDiff addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hRecvS.symm,
      h2Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl, requireAuth_preserves_sacBal h1]
  · rw [hTail req.colTokenId hColTok addrs.swapAggregatorId, h5Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool,
      hCbColBal addrs.swapAggregatorId hRecvS.symm hSwNeCtrl,
      sacTransferOn_preserves_other_token hTokDiff.symm h3 addrs.swapAggregatorId,
      h2Other req.colTokenId hTokDiff.symm hColTok.1 addrs.swapAggregatorId, requireAuth_preserves_sacBal h1]

private theorem multiplyFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : MultiplyRequest} {aOut : AccountPositionState} {swapFee totalCol : Int}
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hFlow : multiplyFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, totalCol), next)) :
    0 < req.debtAmount ∧ 0 ≤ req.strategyFee ∧ req.strategyFee < req.debtAmount ∧
    req.debtAmount - req.strategyFee ≤ req.debtMarket.cash ∧ 0 ≤ req.initialCol ∧ 0 < req.swappedColOut ∧
    totalCol = req.initialCol + req.swappedColOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.debtAmount - req.strategyFee ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId - (req.debtAmount - req.strategyFee) ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId = sacBalOf req.colTokenId env.state.store addrs.poolId + totalCol ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId + ((req.debtAmount - req.strategyFee) - swapFee) ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId - req.swappedColOut := by
  unfold multiplyFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hInitPos, hDebtPos, hFeeNN, hFeeLt⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow; have hLeCash := of_decide_eq_true (requireCond_eq_ok hC2)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, colOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UC hDist)
  obtain ⟨hSwPos, rfl, hSfNN, hSfLe, hPIn, hPOut, hSIn, hSOut⟩ :=
    poolOutSwap_pool_router_bals hDist hDebtTok hColTok hTokDiff h3 hSw
  obtain ⟨_, hLegOther, _, _, _, _, hLegPool, hLegSw⟩ := supplyToPoolCommitLeg_spec hDist hColTok hLeg
  refine ⟨hDebtPos, hFeeNN, hFeeLt, hLeCash, hInitPos, hSwPos, rfl, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.debtTokenId hTokDiff hDebtTok.1 hDebtTok.2.1 addrs.poolId, hPIn,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.poolId, requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hPOut, h2Eff.2.2 addrs.poolId (dist_UP hDist).symm (dist_PC hDist), requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.debtTokenId hTokDiff hDebtTok.1 hDebtTok.2.1 addrs.swapAggregatorId, hSIn,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.swapAggregatorId, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSOut, h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_CSw hDist).symm,
      requireAuth_preserves_sacBal h1]

private theorem repayWithCollateralFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : RepayWithCollateralRequest} {aOut : AccountPositionState} {swapFee excess : Int}
    (hDist : addrs.Distinct) (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hFlow : repayWithCollateralFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, excess), next)) :
    0 < req.colAmount ∧ req.colAmount ≤ req.account.collateral ∧ req.colAmount ≤ req.colMarket.cash ∧
    0 < req.swappedDebtOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.colAmount ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId = sacBalOf req.colTokenId env.state.store addrs.poolId - req.colAmount ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId + min req.swappedDebtOut req.account.debt ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId + (req.colAmount - swapFee) ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId - req.swappedDebtOut := by
  unfold repayWithCollateralFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hColPos, hColLeA, hColLeCash, _⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, dOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSwPos, rfl, hSfNN, hSfLe, hPIn, hPOut, hSIn, hSOut⟩ :=
    poolOutSwap_pool_router_bals hDist hColTok hDebtTok hTokDiff h2 hSw
  obtain ⟨_, hLegOther, _, _, _, _, hLegPool, hLegSw⟩ := repayPoolCommitLeg_spec hDist hDebtTok hLeg
  refine ⟨hColPos, hColLeA, hColLeCash, hSwPos, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.colTokenId hTokDiff hColTok.1 hColTok.2.1 addrs.poolId, hPIn, requireAuth_preserves_sacBal h1]
  · rw [hLegPool (by omega), hPOut, requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.colTokenId hTokDiff hColTok.1 hColTok.2.1 addrs.swapAggregatorId, hSIn, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSOut, requireAuth_preserves_sacBal h1]

private theorem swapCollateralFlow_pool_and_router_bals {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {env next : EnvState} {req : SwapCollateralRequest} {aOut : AccountPositionState} {swapFee newColOut : Int}
    (hDist : addrs.Distinct) (hOldTok : TokenDisjointFromContracts addrs req.oldColTokenId)
    (hNewTok : TokenDisjointFromContracts addrs req.newColTokenId)
    (hFlow : swapCollateralFlow addrs caller env req = ok ((aOut, swapFee, newColOut), next)) :
    0 < req.fromAmount ∧ req.fromAmount ≤ req.account.collateral ∧ req.fromAmount ≤ req.oldColMarket.cash ∧
    0 < req.swappedNewColOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.fromAmount ∧ newColOut = req.swappedNewColOut ∧
    sacBalOf req.oldColTokenId next.state.store addrs.poolId =
      sacBalOf req.oldColTokenId env.state.store addrs.poolId - req.fromAmount ∧
    sacBalOf req.newColTokenId next.state.store addrs.poolId =
      sacBalOf req.newColTokenId env.state.store addrs.poolId + req.swappedNewColOut ∧
    sacBalOf req.oldColTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.oldColTokenId env.state.store addrs.swapAggregatorId + (req.fromAmount - swapFee) ∧
    sacBalOf req.newColTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.newColTokenId env.state.store addrs.swapAggregatorId - req.swappedNewColOut := by
  unfold swapCollateralFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hFromPos, hFromLeA, hFromLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, nOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSwPos, rfl, hSfNN, hSfLe, hPIn, hPOut, hSIn, hSOut⟩ :=
    poolOutSwap_pool_router_bals hDist hOldTok hNewTok hTokDiff h2 hSw
  obtain ⟨_, hLegOther, _, _, _, _, hLegPool, hLegSw⟩ := supplyToPoolCommitLeg_spec hDist hNewTok hLeg
  refine ⟨hFromPos, hFromLeA, hFromLeCash, hSwPos, hSfNN, hSfLe, rfl, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.oldColTokenId hTokDiff hOldTok.1 hOldTok.2.1 addrs.poolId, hPIn, requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hPOut, requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.oldColTokenId hTokDiff hOldTok.1 hOldTok.2.1 addrs.swapAggregatorId, hSIn, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSOut, requireAuth_preserves_sacBal h1]

private theorem swapDebtFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SwapDebtRequest} {aOut : AccountPositionState} {swapFee excess : Int}
    (hDist : addrs.Distinct) (hOldTok : TokenDisjointFromContracts addrs req.oldDebtTokenId)
    (hNewTok : TokenDisjointFromContracts addrs req.newDebtTokenId)
    (hFlow : swapDebtFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, excess), next)) :
    0 < req.newDebtAmount ∧ 0 ≤ req.strategyFee ∧ req.strategyFee < req.newDebtAmount ∧
    req.newDebtAmount - req.strategyFee ≤ req.newDebtMarket.cash ∧ 0 < req.swappedOldDebtOut ∧
    0 ≤ swapFee ∧ swapFee ≤ req.newDebtAmount - req.strategyFee ∧
    sacBalOf req.newDebtTokenId next.state.store addrs.poolId =
      sacBalOf req.newDebtTokenId env.state.store addrs.poolId - (req.newDebtAmount - req.strategyFee) ∧
    sacBalOf req.oldDebtTokenId next.state.store addrs.poolId =
      sacBalOf req.oldDebtTokenId env.state.store addrs.poolId + min req.swappedOldDebtOut req.account.debt ∧
    sacBalOf req.newDebtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.newDebtTokenId env.state.store addrs.swapAggregatorId + ((req.newDebtAmount - req.strategyFee) - swapFee) ∧
    sacBalOf req.oldDebtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.oldDebtTokenId env.state.store addrs.swapAggregatorId - req.swappedOldDebtOut := by
  unfold swapDebtFlow at hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hNewPos, hFeeNN, hFeeLt, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow; have hLeCash := of_decide_eq_true (requireCond_eq_ok hC2)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟨sf, oOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨hSwPos, rfl, hSfNN, hSfLe, hPIn, hPOut, hSIn, hSOut⟩ :=
    poolOutSwap_pool_router_bals hDist hNewTok hOldTok hTokDiff.symm h2 hSw
  obtain ⟨_, hLegOther, _, _, _, _, hLegPool, hLegSw⟩ := repayPoolCommitLeg_spec hDist hOldTok hLeg
  refine ⟨hNewPos, hFeeNN, hFeeLt, hLeCash, hSwPos, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.newDebtTokenId hTokDiff.symm hNewTok.1 hNewTok.2.1 addrs.poolId, hPIn, requireAuth_preserves_sacBal h1]
  · rw [hLegPool (by omega), hPOut, requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.newDebtTokenId hTokDiff.symm hNewTok.1 hNewTok.2.1 addrs.swapAggregatorId, hSIn, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSOut, requireAuth_preserves_sacBal h1]

private theorem defindexDeposit_pool_ctrl_router {addrs : ProtocolAddrs}
    {env next : EnvState} {req : DeFindexDepositRequest} {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : defindexDepositFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    sacBalOf req.tokenId next.state.store addrs.controllerId = sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId = sacBalOf req.tokenId env.state.store addrs.swapAggregatorId := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UD hDist)
  obtain ⟨_, _, _, h3Diff, _, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.2.2.2 h3
  have h3Eff := h3Diff (dist_DP hDist); obtain ⟨_, _, h4Tok, _⟩ := invokeWriteEmit_spec h4
  exact ⟨by rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.controllerId, h4Tok req.tokenId hTok.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_DC hDist).symm (dist_PC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_DC hDist).symm, requireAuth_preserves_sacBal h1],
    by rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.swapAggregatorId, h4Tok req.tokenId hTok.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.2.2.1.2 (dist_pairs hDist).2.1.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.2.2.1.2, requireAuth_preserves_sacBal h1]⟩

private theorem defindexWithdrawBounded_pool_ctrl_router {addrs : ProtocolAddrs}
    {vault : StellarAsset.Address} {env next : EnvState} {req : DeFindexBoundedWithdrawRequest}
    {mOut : PoolMarketState} {aOut : AccountPositionState} {isFull : Bool} {actualPaid : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecP : req.recipient ≠ addrs.poolId) (hRecC : req.recipient ≠ addrs.controllerId)
    (hRecS : req.recipient ≠ addrs.swapAggregatorId)
    (hFlow : defindexWithdrawBoundedFlow addrs vault env req = ok ((mOut, aOut, isFull, actualPaid), next)) :
    0 < actualPaid ∧ actualPaid ≤ req.account.collateral ∧ actualPaid ≤ req.market.cash ∧
    mOut = { req.market with cash := req.market.cash - actualPaid, totalSupplied := req.market.totalSupplied - actualPaid } ∧
    aOut = { req.account with collateral := req.account.collateral - actualPaid } ∧
    sacBalOf req.tokenId next.state.store addrs.poolId = sacBalOf req.tokenId env.state.store addrs.poolId - actualPaid ∧
    sacBalOf req.tokenId next.state.store addrs.controllerId = sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId = sacBalOf req.tokenId env.state.store addrs.swapAggregatorId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot.contract ≠ addrs.defindexId →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold defindexWithdrawBoundedFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hAmtC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPaidPos, hLeCol, hLeCash, _⟩ := of_decide_eq_true (requireCond_eq_ok hAmtC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  have h2Eff := h2Diff hRecP.symm
  obtain ⟨e5', h5Eq, _, h5Store, _⟩ :=
    emitEventOn_spec e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8]
      (StellarAsset.intValue (if decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
        then unscaleSupplyFloor req.principal req.supplyIndex req.decScale else req.requestedAmount))
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hTail : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok e5.state.store p = sacBalOf tok e2.state.store p := by
    intro tok hT p
    have hE4 : sacBalOf tok e4.state.store p = sacBalOf tok e3.state.store p := by
      by_cases hF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
      · simp only [hF, ↓reduceIte] at h4; exact storageRemoveOn_preserves_sacBal hT.2.2.2.symm h4 p
      · simp only [Bool.eq_false_iff.mpr hF, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4; rfl
    rw [h5Store, hE4, storageSetOn_preserves_sacBal hT.2.1.symm h3 p]
  refine ⟨hPaidPos, hLeCol, hLeCash, rfl, rfl,
    by rw [hTail req.tokenId hTok addrs.poolId, h2Eff.1, requireAuth_preserves_sacBal h1],
    by rw [hTail req.tokenId hTok addrs.controllerId, h2Eff.2.2 addrs.controllerId (dist_PC hDist).symm hRecC.symm, requireAuth_preserves_sacBal h1],
    by rw [hTail req.tokenId hTok addrs.swapAggregatorId, h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm hRecS.symm, requireAuth_preserves_sacBal h1],
    fun slot hNT hNonSac hNonPool hNonDefx hNonCtrl => ?_⟩
  have hE4Slot : e4.state.store slot = e3.state.store slot := by
    by_cases hF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
    · simp only [hF, ↓reduceIte] at h4
      exact storageRemoveOn_preserves_other_slots h4 _ (fun h => hNonDefx (congrArg Storage.Slot.contract h))
    · simp only [Bool.eq_false_iff.mpr hF, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4; rfl
  rw [h5Store, hE4Slot, storageSetOn_preserves_other_slots h3 _ hNonCtrl, h2Slot slot hNT hNonSac hNonPool,
    HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

private theorem swapAggregatorReserve_other_bals_and_slots {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SwapRequest} {staticFee refFee payout : Int}
    (hDist : addrs.Distinct) (hTokIn : TokenDisjointFromContracts addrs req.tokenIn)
    (hTokOut : TokenDisjointFromContracts addrs req.tokenOut)
    (hTrPool : req.trader ≠ addrs.poolId) (hTrCtrl : req.trader ≠ addrs.controllerId)
    (hRecPool : req.recipient ≠ addrs.poolId) (hRecCtrl : req.recipient ≠ addrs.controllerId)
    (hVenPool : req.venueId ≠ addrs.poolId) (hVenCtrl : req.venueId ≠ addrs.controllerId)
    (hFlow : swapAggregatorReserveExecute addrs env req = ok ((staticFee, refFee, payout), next)) :
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.poolId = sacBalOf tok env.state.store addrs.poolId ∧
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  unfold swapAggregatorReserveExecute at hFlow
  obtain ⟨⟨⟩, _, hExec⟩ := result_bind_ok hFlow; obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨_, _, _⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  obtain ⟨_, _, _, _, _, hVenSw, _, _, hTrSw, hRecSw, _, _,
      sAuth, sPull, sHopIn, sHopOut, sAdmin, sRef, sRes, sPay,
      hAuth, hPull, _, hHopIn, hHopOut, _, _, hAdmin, hRef, hRes, hPay, rfl⟩ :=
    swapReserveBody_ok_elim (req := { req with coMingleReserves := true }) rfl hRun
  have ⟨_, _, hAuthSlot⟩ := nestedRequireAuth_elim hAuth
  have hSwNePool : addrs.swapAggregatorId ≠ addrs.poolId := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl : addrs.swapAggregatorId ≠ addrs.controllerId := (dist_CSw hDist).symm
  have hBalPres : ∀ p, p ≠ req.trader → p ≠ req.recipient → p ≠ req.venueId → p ≠ addrs.swapAggregatorId →
      ∀ tok, TokenDisjointFromContracts addrs tok → sacBalOf tok sPay.store p = sacBalOf tok env.state.store p := by
    intro p hpTr hpRec hpVen hpSw tok hT
    have hPayB : sacBalOf tok sPay.store p = sacBalOf tok sRes.store p := by
      by_cases hEq : tok = req.tokenOut
      · subst hEq; exact ((nestedSacTransfer_balance_effect hPay).2.2 hRecSw.symm).2.2 p hpSw hpRec
      · exact nestedSacTransfer_preserves_other_token hEq hPay p
    have hHopOutB : sacBalOf tok sHopOut.store p = sacBalOf tok sHopIn.store p := by
      by_cases hEq : tok = req.tokenOut
      · subst hEq; exact ((nestedSacTransfer_balance_effect hHopOut).2.2 hVenSw).2.2 p hpVen hpSw
      · exact nestedSacTransfer_preserves_other_token hEq hHopOut p
    have hHopInB : sacBalOf tok sHopIn.store p = sacBalOf tok sPull.store p := by
      by_cases hEq : tok = req.tokenIn
      · subst hEq; exact ((nestedSacTransfer_balance_effect hHopIn).2.2 hVenSw.symm).2.2 p hpSw hpVen
      · exact nestedSacTransfer_preserves_other_token hEq hHopIn p
    have hPullB : sacBalOf tok sPull.store p = sacBalOf tok sAuth.store p := by
      by_cases hEq : tok = req.tokenIn
      · subst hEq; exact ((nestedSacTransfer_balance_effect hPull).2.2 hTrSw).2.2 p hpTr hpSw
      · exact nestedSacTransfer_preserves_other_token hEq hPull p
    rw [hPayB, (swapCondStorageSet_preserves_sacBal hT.2.2.1 hRes).1 p,
      (swapCondStorageSet_preserves_sacBal hT.2.2.1 hRef).1 p,
      (swapCondStorageSet_preserves_sacBal hT.2.2.1 hAdmin).1 p, hHopOutB, hHopInB, hPullB]
    exact sacBalOf_eq_of_slot_eq (hAuthSlot _ (by simp))
  refine ⟨fun tok hT => ⟨hBalPres addrs.poolId hTrPool.symm hRecPool.symm hVenPool.symm hSwNePool.symm tok hT,
    hBalPres addrs.controllerId hTrCtrl.symm hRecCtrl.symm hVenCtrl.symm hSwNeCtrl.symm tok hT⟩, fun aid => ?_⟩
  dsimp only [LedgerState.popAuthFrame]
  have hNonOut : ∀ o, (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨req.tokenOut, .persistent, SacContractBalance.key o⟩ := fun _ h => hTokOut.2.1 (congrArg Storage.Slot.contract h).symm
  have hNonIn : ∀ o, (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨req.tokenIn, .persistent, SacContractBalance.key o⟩ := fun _ h => hTokIn.2.1 (congrArg Storage.Slot.contract h).symm
  have hNonSw : ∀ k, (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.swapAggregatorId, .persistent, k⟩ := fun _ h => hSwNeCtrl (congrArg Storage.Slot.contract h).symm
  rw [nestedSacTransfer_preserves_non_sac_slots hPay _ (by simp) hNonOut,
    (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRes).2 _ (hNonSw _),
    (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRef).2 _ (hNonSw _),
    (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hAdmin).2 _ (hNonSw _),
    nestedSacTransfer_preserves_non_sac_slots hHopOut _ (by simp) hNonOut,
    nestedSacTransfer_preserves_non_sac_slots hHopIn _ (by simp) hNonIn,
    nestedSacTransfer_preserves_non_sac_slots hPull _ (by simp) hNonIn]
  exact hAuthSlot _ (by simp)

private theorem migrateDebtLegs_pool_inv {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {tokens : List Auth.ContractId}
    {env next : EnvState} {legs : List BlendDebtLeg} {mktsFn : Auth.ContractId → PoolMarketState}
    {mktsOut : List PoolMarketState} {resFn : Auth.ContractId → Int}
    (hDist : addrs.Distinct) (hBlNeSw : blendPoolId ≠ addrs.swapAggregatorId)
    (hTokDisj : ∀ tok ∈ tokens, TokenDisjointFromContracts addrs tok)
    (hUniq : (legs.map (·.tokenId)).Nodup)
    (hLegsOk : ∀ d ∈ legs, d.tokenId ∈ tokens ∧ d.tokenId ≠ blendPoolId ∧ d.market = mktsFn d.tokenId)
    (hMktInv : ∀ tok ∈ tokens,
      0 ≤ (mktsFn tok).cash ∧ (mktsFn tok).cash ≤ sacBalOf tok env.state.store addrs.poolId ∧
      0 ≤ (mktsFn tok).revenue ∧ (mktsFn tok).totalSupplied + (mktsFn tok).revenue ≤ (mktsFn tok).cash + (mktsFn tok).totalBorrowed)
    (hSwInv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok env.state.store addrs.swapAggregatorId)
    (hRun : migrateDebtLegs addrs blendPoolId hubId env legs = ok (mktsOut, next)) :
    let mkts' := updateMarketsPairs mktsFn ((legs.map (·.tokenId)).zip mktsOut)
    (∀ d ∈ legs, 0 ≤ d.repayActual) ∧
    (∀ tok ∈ tokens,
      (mkts' tok).revenue = (mktsFn tok).revenue ∧
      0 ≤ (mkts' tok).cash ∧ (mkts' tok).cash ≤ sacBalOf tok next.state.store addrs.poolId ∧
      0 ≤ (mkts' tok).revenue ∧ (mkts' tok).totalSupplied + (mkts' tok).revenue ≤ (mkts' tok).cash + (mkts' tok).totalBorrowed) ∧
    (∀ tok ∈ tokens, sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ tok ∈ tokens, sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok, tok ∉ legs.map (·.tokenId) → mkts' tok = mktsFn tok) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  induction legs generalizing env next mktsFn mktsOut with
  | nil =>
    simp only [migrateDebtLegs, ok.injEq, Prod.mk.injEq] at hRun; obtain ⟨rfl, rfl⟩ := hRun
    exact ⟨fun _ h => absurd h (by simp), fun tok hT => ⟨rfl, hMktInv tok hT⟩,
      fun _ _ => rfl, fun _ _ => rfl, fun _ _ => rfl, fun _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateDebtLegs at hRun
    obtain ⟨⟨m1, e1⟩, hStep, hRest0⟩ := result_bind_ok hRun; obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hRest0
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegOk := hLegsOk leg (by simp); have hLegTok := hTokDisj leg.tokenId hLegOk.1
    simp only [List.map_cons, List.nodup_cons] at hUniq; obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    obtain ⟨hCapPos, hRepNN, hRepLe, hCapCash, rfl, _, hCtrl1, _, hP1, hPOth, hSw1', hAcct1⟩ :=
      migrateDebtLegStep_spec hDist hLegTok hLegOk.2.1 hStep
    have hSw1 := hSw1' hBlNeSw
    let m1 : PoolMarketState := { leg.market with cash := leg.market.cash - leg.repayActual, totalBorrowed := leg.market.totalBorrowed + leg.repayActual }
    have hMkt1Inv : ∀ tok ∈ tokens, 0 ≤ (updateFn mktsFn leg.tokenId m1 tok).cash ∧
        (updateFn mktsFn leg.tokenId m1 tok).cash ≤ sacBalOf tok e1.state.store addrs.poolId ∧
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).revenue ∧
        (updateFn mktsFn leg.tokenId m1 tok).totalSupplied + (updateFn mktsFn leg.tokenId m1 tok).revenue ≤
          (updateFn mktsFn leg.tokenId m1 tok).cash + (updateFn mktsFn leg.tokenId m1 tok).totalBorrowed := by
      intro tok hT; have hOld := hMktInv tok hT; rw [hLegOk.2.2] at hCapCash
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; dsimp only [m1]; rw [hP1, hLegOk.2.2]; omega
      · simp only [updateFn, hEq, ↓reduceIte]; rw [hPOth tok (hTokDisj tok hT) hEq]; exact hOld
    have hRestOk : ∀ d ∈ rest, d.tokenId ∈ tokens ∧ d.tokenId ≠ blendPoolId ∧ d.market = updateFn mktsFn leg.tokenId m1 d.tokenId := by
      intro d hd; have hd0 := hLegsOk d (by simp [hd])
      have hNe : d.tokenId ≠ leg.tokenId := fun h => hNotInRest (h ▸ List.mem_map.mpr ⟨d, hd, rfl⟩)
      exact ⟨hd0.1, hd0.2.1, by simp [updateFn, hNe, hd0.2.2]⟩
    have hSw1Inv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok e1.state.store addrs.swapAggregatorId := by
      intro tok hT; rw [hSw1 tok (hTokDisj tok hT)]; exact hSwInv tok hT
    have hIH := ih hNodupRest hRestOk hMkt1Inv hSw1Inv hRest
    dsimp only at hIH ⊢
    have hMkEq : updateMarketsPairs mktsFn (((leg :: rest).map (·.tokenId)).zip mktsOut) =
        updateMarketsPairs (updateFn mktsFn leg.tokenId m1) ((rest.map (·.tokenId)).zip ms) := by rw [← hMkts]; rfl
    rw [hMkEq]
    refine ⟨fun d hd => ?_, fun tok hT => ?_, fun tok hT => (hIH.2.2.1 tok hT).trans (hSw1 tok (hTokDisj tok hT)),
      fun tok hT => (hIH.2.2.2.1 tok hT).trans (hCtrl1 tok (hTokDisj tok hT)), fun tok hNotIn => ?_,
      fun aid => (hIH.2.2.2.2.2 aid).trans (hAcct1 aid)⟩
    · rcases List.mem_cons.mp hd with rfl | hd
      · exact hRepNN
      · exact hIH.1 d hd
    · have hS := hIH.2.1 tok hT; refine ⟨?_, hS.2⟩; rw [hS.1]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp [updateFn, m1, hLegOk.2.2]
      · simp [updateFn, hEq]
    · have hNe : tok ≠ leg.tokenId := fun h => hNotIn (by simp [h])
      rw [hIH.2.2.2.2.1 tok (fun h => hNotIn (by simp [h]))]; simp [updateFn, hNe]

private theorem migrateWithdrawLegs_pool_inv {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {tokens : List Auth.ContractId}
    {env next : EnvState} {legs : List BlendWithdrawLeg} {mktsFn : Auth.ContractId → PoolMarketState}
    {mktsOut : List PoolMarketState} {resFn : Auth.ContractId → Int}
    (hDist : addrs.Distinct) (hBlNeSw : blendPoolId ≠ addrs.swapAggregatorId)
    (hTokDisj : ∀ tok ∈ tokens, TokenDisjointFromContracts addrs tok)
    (hUniq : (legs.map (·.tokenId)).Nodup)
    (hLegsOk : ∀ w ∈ legs, w.tokenId ∈ tokens ∧ w.tokenId ≠ blendPoolId ∧ w.market = mktsFn w.tokenId)
    (hMktInv : ∀ tok ∈ tokens,
      0 ≤ (mktsFn tok).cash ∧ (mktsFn tok).cash ≤ sacBalOf tok env.state.store addrs.poolId ∧
      0 ≤ (mktsFn tok).revenue ∧ (mktsFn tok).totalSupplied + (mktsFn tok).revenue ≤ (mktsFn tok).cash + (mktsFn tok).totalBorrowed)
    (hSwInv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok env.state.store addrs.swapAggregatorId)
    (hRun : migrateWithdrawLegs addrs blendPoolId hubId env legs = ok (mktsOut, next)) :
    let mkts' := updateMarketsPairs mktsFn ((legs.map (·.tokenId)).zip mktsOut)
    (∀ w ∈ legs, 0 < w.sweptAmount) ∧
    (∀ tok ∈ tokens,
      (mkts' tok).revenue = (mktsFn tok).revenue ∧
      0 ≤ (mkts' tok).cash ∧ (mkts' tok).cash ≤ sacBalOf tok next.state.store addrs.poolId ∧
      0 ≤ (mkts' tok).revenue ∧ (mkts' tok).totalSupplied + (mkts' tok).revenue ≤ (mkts' tok).cash + (mkts' tok).totalBorrowed) ∧
    (∀ tok ∈ tokens, sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ tok ∈ tokens, sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  induction legs generalizing env next mktsFn mktsOut with
  | nil =>
    simp only [migrateWithdrawLegs, ok.injEq, Prod.mk.injEq] at hRun; obtain ⟨rfl, rfl⟩ := hRun
    exact ⟨fun _ h => absurd h (by simp), fun tok hT => ⟨rfl, hMktInv tok hT⟩,
      fun _ _ => rfl, fun _ _ => rfl, fun _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateWithdrawLegs at hRun
    obtain ⟨⟨m1, e1⟩, hStep, hRest0⟩ := result_bind_ok hRun; obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hRest0
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegOk := hLegsOk leg (by simp); have hLegTok := hTokDisj leg.tokenId hLegOk.1
    simp only [List.map_cons, List.nodup_cons] at hUniq; obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    obtain ⟨hSwPos, _, rfl, _, hCtrl1, _, hP1, hPOth, hSw1', hAcct1⟩ :=
      migrateWithdrawLegStep_spec hDist hLegTok hLegOk.2.1 hStep
    have hSw1 := hSw1' hBlNeSw
    let m1 : PoolMarketState := { leg.market with cash := leg.market.cash + leg.sweptAmount, totalSupplied := leg.market.totalSupplied + leg.sweptAmount }
    have hMkt1Inv : ∀ tok ∈ tokens, 0 ≤ (updateFn mktsFn leg.tokenId m1 tok).cash ∧
        (updateFn mktsFn leg.tokenId m1 tok).cash ≤ sacBalOf tok e1.state.store addrs.poolId ∧
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).revenue ∧
        (updateFn mktsFn leg.tokenId m1 tok).totalSupplied + (updateFn mktsFn leg.tokenId m1 tok).revenue ≤
          (updateFn mktsFn leg.tokenId m1 tok).cash + (updateFn mktsFn leg.tokenId m1 tok).totalBorrowed := by
      intro tok hT; have hOld := hMktInv tok hT
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; dsimp only [m1]; rw [hP1, hLegOk.2.2]; omega
      · simp only [updateFn, hEq, ↓reduceIte]; rw [hPOth tok (hTokDisj tok hT) hEq]; exact hOld
    have hRestOk : ∀ w ∈ rest, w.tokenId ∈ tokens ∧ w.tokenId ≠ blendPoolId ∧ w.market = updateFn mktsFn leg.tokenId m1 w.tokenId := by
      intro w hw; have hw0 := hLegsOk w (by simp [hw])
      have hNe : w.tokenId ≠ leg.tokenId := fun h => hNotInRest (h ▸ List.mem_map.mpr ⟨w, hw, rfl⟩)
      exact ⟨hw0.1, hw0.2.1, by simp [updateFn, hNe, hw0.2.2]⟩
    have hSw1Inv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok e1.state.store addrs.swapAggregatorId := by
      intro tok hT; rw [hSw1 tok (hTokDisj tok hT)]; exact hSwInv tok hT
    have hIH := ih hNodupRest hRestOk hMkt1Inv hSw1Inv hRest
    dsimp only at hIH ⊢
    have hMkEq : updateMarketsPairs mktsFn (((leg :: rest).map (·.tokenId)).zip mktsOut) =
        updateMarketsPairs (updateFn mktsFn leg.tokenId m1) ((rest.map (·.tokenId)).zip ms) := by rw [← hMkts]; rfl
    rw [hMkEq]
    refine ⟨fun w hw => ?_, fun tok hT => ?_, fun tok hT => (hIH.2.2.1 tok hT).trans (hSw1 tok (hTokDisj tok hT)),
      fun tok hT => (hIH.2.2.2.1 tok hT).trans (hCtrl1 tok (hTokDisj tok hT)),
      fun aid => (hIH.2.2.2.2 aid).trans (hAcct1 aid)⟩
    · rcases List.mem_cons.mp hw with rfl | hw
      · exact hSwPos
      · exact hIH.1 w hw
    · have hS := hIH.2.1 tok hT; refine ⟨?_, hS.2⟩; rw [hS.1]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp [updateFn, m1, hLegOk.2.2]
      · simp [updateFn, hEq]

private theorem stepProtocol_finish_one {st : ProtocolState} {s : ProtocolStep}
    {nextEnv : EnvState} {t : Auth.ContractId} {mOut : PoolMarketState}
    {aid0 : Nat} {aOut : AccountPositionState}
    (hInv : GlobalSolvencyInv st)
    (hTouchEq : ∀ aid, s.touchesAccount aid = decide (aid0 = aid))
    (hIn : t ∈ st.tokens)
    (hMOut : 0 ≤ mOut.cash ∧ mOut.cash ≤ sacBalOf t nextEnv.state.store st.addrs.poolId ∧
      0 ≤ mOut.revenue ∧ mOut.totalSupplied + mOut.revenue ≤ mOut.cash + mOut.totalBorrowed ∧
      (st.markets t).revenue ≤ mOut.revenue)
    (hAOut : 0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧ 0 ≤ aOut.collateralAlt ∧ 0 ≤ aOut.debtAlt)
    (hSwT : sacBalOf t nextEnv.state.store st.addrs.swapAggregatorId =
      sacBalOf t st.env.state.store st.addrs.swapAggregatorId)
    (hCtrlT : sacBalOf t nextEnv.state.store st.addrs.controllerId =
      sacBalOf t st.env.state.store st.addrs.controllerId)
    (hOtherSlot : ∀ tok ∈ st.tokens, tok ≠ t → ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability = .persistent → slot.contract = tok → nextEnv.state.store slot = st.env.state.store slot)
    (hOtherAcct : ∀ aid, aid < 2^64 → aid0 ≠ aid →
      nextEnv.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) :
    let st' : ProtocolState := { st with
      env := nextEnv, markets := updateFn st.markets t mOut, accounts := updateFn st.accounts aid0 aOut }
    GlobalSolvencyInv st' ∧ st'.addrs = st.addrs ∧ st'.tokens = st.tokens ∧
    st'.preExistingCtrl = st.preExistingCtrl ∧
    (∀ tok ∈ st.tokens, (st.markets tok).revenue ≤ (st'.markets tok).revenue ∧ st.routerReserved tok ≤ st'.routerReserved tok) ∧
    (∀ aid, aid < 2^64 → s.touchesAccount aid = false →
      st'.accounts aid = st.accounts aid ∧
      st'.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  rcases hInv with ⟨hDist, hTokNodup, hTokDisj, hMktInv, hSwInv, hCtrlInv, hAcctInv⟩
  refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
    rfl, rfl, rfl, fun tok _ => ?_, fun aid hAidLt2 hTouch => ?_⟩
  · by_cases hEq : tok = t
    · subst tok; simp only [updateFn, ↓reduceIte]; exact ⟨hMOut.1, hMOut.2.1, hMOut.2.2.1, hMOut.2.2.2.1⟩
    · simp only [updateFn, hEq, ↓reduceIte]
      rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT hEq)).1]; exact hMktInv tok hT
  · by_cases hEq : tok = t
    · subst tok; rw [hSwT]; exact hSwInv t hIn
    · rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT hEq)).2.1]; exact hSwInv tok hT
  · by_cases hEq : tok = t
    · subst tok; rw [hCtrlT]; exact hCtrlInv t hIn
    · rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT hEq)).2.2]; exact hCtrlInv tok hT
  · by_cases hEq : aid = aid0
    · subst aid; simp only [updateFn, ↓reduceIte]; exact hAOut
    · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
  · by_cases hEq : tok = t
    · subst tok; simp [updateFn, hMOut.2.2.2.2]
    · simp [updateFn, hEq]
  · rw [hTouchEq aid, decide_eq_false_iff_not] at hTouch
    exact ⟨by simp [updateFn, Ne.symm hTouch], hOtherAcct aid hAidLt2 hTouch⟩

private theorem stepProtocol_finish_two {st : ProtocolState} {s : ProtocolStep}
    {nextEnv : EnvState} {t1 t2 : Auth.ContractId} {m1 m2 : PoolMarketState}
    {aid0 : Nat} {aOut : AccountPositionState}
    (hInv : GlobalSolvencyInv st)
    (hTouchEq : ∀ aid, s.touchesAccount aid = decide (aid0 = aid))
    (hIn1 : t1 ∈ st.tokens) (hIn2 : t2 ∈ st.tokens)
    (hM1 : 0 ≤ m1.cash ∧ m1.cash ≤ sacBalOf t1 nextEnv.state.store st.addrs.poolId ∧
      0 ≤ m1.revenue ∧ m1.totalSupplied + m1.revenue ≤ m1.cash + m1.totalBorrowed ∧
      (st.markets t1).revenue ≤ m1.revenue)
    (hM2 : 0 ≤ m2.cash ∧ m2.cash ≤ sacBalOf t2 nextEnv.state.store st.addrs.poolId ∧
      0 ≤ m2.revenue ∧ m2.totalSupplied + m2.revenue ≤ m2.cash + m2.totalBorrowed ∧
      (st.markets t2).revenue ≤ m2.revenue)
    (hAOut : 0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧ 0 ≤ aOut.collateralAlt ∧ 0 ≤ aOut.debtAlt)
    (hSw1 : st.routerReserved t1 ≤ sacBalOf t1 nextEnv.state.store st.addrs.swapAggregatorId)
    (hSw2 : st.routerReserved t2 ≤ sacBalOf t2 nextEnv.state.store st.addrs.swapAggregatorId)
    (hCtrl1 : sacBalOf t1 nextEnv.state.store st.addrs.controllerId =
      sacBalOf t1 st.env.state.store st.addrs.controllerId)
    (hCtrl2 : sacBalOf t2 nextEnv.state.store st.addrs.controllerId =
      sacBalOf t2 st.env.state.store st.addrs.controllerId)
    (hOtherSlot : ∀ tok ∈ st.tokens, tok ≠ t1 → tok ≠ t2 → ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot.durability = .persistent → slot.contract = tok → nextEnv.state.store slot = st.env.state.store slot)
    (hOtherAcct : ∀ aid, aid < 2^64 → aid0 ≠ aid →
      nextEnv.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) :
    let st' : ProtocolState := { st with
      env := nextEnv
      markets := updateFn (updateFn st.markets t1 m1) t2 m2
      accounts := updateFn st.accounts aid0 aOut }
    GlobalSolvencyInv st' ∧ st'.addrs = st.addrs ∧ st'.tokens = st.tokens ∧
    st'.preExistingCtrl = st.preExistingCtrl ∧
    (∀ tok ∈ st.tokens, (st.markets tok).revenue ≤ (st'.markets tok).revenue ∧ st.routerReserved tok ≤ st'.routerReserved tok) ∧
    (∀ aid, aid < 2^64 → s.touchesAccount aid = false →
      st'.accounts aid = st.accounts aid ∧
      st'.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  rcases hInv with ⟨hDist, hTokNodup, hTokDisj, hMktInv, hSwInv, hCtrlInv, hAcctInv⟩
  refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
    rfl, rfl, rfl, fun tok _ => ?_, fun aid hAidLt2 hTouch => ?_⟩
  · by_cases h2 : tok = t2
    · subst tok; simp only [updateFn, ↓reduceIte]; exact ⟨hM2.1, hM2.2.1, hM2.2.2.1, hM2.2.2.2.1⟩
    · by_cases h1 : tok = t1
      · subst tok; simp only [updateFn, h2, ↓reduceIte]; exact ⟨hM1.1, hM1.2.1, hM1.2.2.1, hM1.2.2.2.1⟩
      · simp only [updateFn, h2, h1, ↓reduceIte]
        rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT h1 h2)).1]; exact hMktInv tok hT
  · by_cases h2 : tok = t2
    · subst tok; exact ⟨(hSwInv t2 hIn2).1, hSw2⟩
    · by_cases h1 : tok = t1
      · subst tok; exact ⟨(hSwInv t1 hIn1).1, hSw1⟩
      · rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT h1 h2)).2.1]; exact hSwInv tok hT
  · by_cases h2 : tok = t2
    · subst tok; rw [hCtrl2]; exact hCtrlInv t2 hIn2
    · by_cases h1 : tok = t1
      · subst tok; rw [hCtrl1]; exact hCtrlInv t1 hIn1
      · rw [(other_bals_of_slot1 (addrs := st.addrs) (hOtherSlot tok hT h1 h2)).2.2]; exact hCtrlInv tok hT
  · by_cases hEq : aid = aid0
    · subst aid; simp only [updateFn, ↓reduceIte]; exact hAOut
    · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
  · by_cases h2 : tok = t2
    · subst tok; simp [updateFn, hM2.2.2.2.2]
    · by_cases h1 : tok = t1
      · subst tok; simp [updateFn, h2, hM1.2.2.2.2]
      · simp [updateFn, h2, h1]
  · rw [hTouchEq aid, decide_eq_false_iff_not] at hTouch
    exact ⟨by simp [updateFn, Ne.symm hTouch], hOtherAcct aid hAidLt2 hTouch⟩

theorem stepProtocol_preserves_inv (st st' : ProtocolState) (s : ProtocolStep)
    (hInv : GlobalSolvencyInv st)
    (hStep : stepProtocol st s = ok st') :
    GlobalSolvencyInv st' ∧
    st'.addrs = st.addrs ∧
    st'.tokens = st.tokens ∧
    st'.preExistingCtrl = st.preExistingCtrl ∧
    (∀ tok ∈ st.tokens,
      (st.markets tok).revenue ≤ (st'.markets tok).revenue ∧
      st.routerReserved tok ≤ st'.routerReserved tok) ∧
    (∀ aid, aid < 2^64 → s.touchesAccount aid = false →
      st'.accounts aid = st.accounts aid ∧
      st'.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st.env.state.store ⟨st.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  have ⟨hDist, hTokNodup, hTokDisj, hMktInv, hSwInv, hCtrlInv, hAcctInv⟩ := hInv
  cases s with
  | supply req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, _, _, _, hPool, hCtrl, hSlot, _⟩ :=
      controllerSupplyFlow_conservation_and_isolation st.addrs st.env nextEnv req _ _ hDist hTok hFlow
    have hMA : mOut = { req.market with cash := req.market.cash + req.amount, totalSupplied := req.market.totalSupplied + req.amount } ∧
        aOut = { req.account with collateral := req.account.collateral + req.amount } := by
      unfold controllerSupplyFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.symm⟩
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hMA.1, hPool, hMktEq]; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hMA.2, hAcctEq]; dsimp only; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩)
      (controllerSupply_router_bal hDist hTok hFlow) hCtrl
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | borrow caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, hRec5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    unfold controllerBorrowFlow at hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨hGuard, rfl, rfl, _, _, hSlot, _, hBals⟩ := poolOutControllerFlow_spec hDist hTok hRec5 hFlow
    have ⟨hPos, hLeCash⟩ := of_decide_eq_true hGuard
    have ⟨hPool, hCtrl, hSw⟩ := hBals hRecP hRecC hRecS
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hPool, hMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAcctEq] at *; dsimp only; exact ⟨hOldA.1, by omega, hOldA.2.2.1, hOldA.2.2.2⟩)
      hSw hCtrl
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | withdraw caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, hRec5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hGuard, rfl, rfl, _, _, hSlot, _, hBals⟩ := poolOutControllerFlow_spec hDist hTok hRec5 hFlow
    have ⟨hPos, hLeCol, hLeCash⟩ := of_decide_eq_true hGuard
    have ⟨hPool, hCtrl, hSw⟩ := hBals hRecP hRecC hRecS
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hPool, hMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAcctEq] at *; dsimp only; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩)
      hSw hCtrl
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | repay req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut, refund⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPosOff, _, _, hDebtNN, _, hPool, hSlot, _⟩ :=
      controllerRepayFlow_conservation_and_isolation st.addrs st.env nextEnv req _ _ refund hDist hTok hFlow
    obtain ⟨hCtrl, hSw⟩ := controllerRepay_ctrl_router_bals hDist hTok hFlow
    have hMA : mOut = { req.market with
        cash := req.market.cash + min req.amountOffered req.account.debt
        totalBorrowed := req.market.totalBorrowed - min req.amountOffered req.account.debt } ∧
        aOut = { req.account with debt := req.account.debt - min req.amountOffered req.account.debt } := by
      unfold controllerRepayFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.1.symm⟩
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    have hMinNN : 0 ≤ min req.amountOffered req.account.debt := le_min hPosOff.le (hAcctEq ▸ hOldA.2.1)
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hMA.1, hPool, hMktEq]; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hMA.2, hAcctEq]; dsimp only; exact ⟨hOldA.1, by omega, hOldA.2.2.1, hOldA.2.2.2⟩)
      hSw hCtrl
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | liquidate req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have hCond := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCond
    have ⟨hColIn, hDebtIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq⟩ := of_decide_eq_true hCond.1
    have hNoCollapse : isSocializableBadDebt
        (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = false := by simpa using hCond.2
    obtain ⟨⟨⟨aOut, seizedNet, protFee, socialized⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn; have hColTok := hTokDisj req.colTokenId hColIn
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, hSlot, _⟩ :=
      controllerLiquidateFlow_conservation_and_isolation st.addrs st.env nextEnv req aOut seizedNet protFee socialized
        hDist hDebtTok hColTok hTokDiff.symm hFlow
    obtain ⟨hColNN, hDebtNN, hColAltEq, hDebtAltEq, hProtNN, hSeizLeCash, hSeizAdd,
        hPoolDebt, hPoolCol, hCtrlDebt, hCtrlCol, hSwDebt, hSwCol⟩ :=
      controllerLiquidate_bals hDist hDebtTok hColTok hTokDiff hNoCollapse hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; have hOldCM := hMktInv req.colTokenId hColIn
    have hOldA := hAcctInv req.accountId
    have hNRNN : 0 ≤ req.netRepay := by
      unfold LiquidateRequest.netRepay
      exact le_min (by
        unfold controllerLiquidateFlow at hFlow
        obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
        obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟩, hB1, _⟩ := result_bind_ok hF
        exact le_of_lt (of_decide_eq_true (requireCond_eq_ok hB1)).1) (hAcctEq ▸ hOldA.2.1)
    exact stepProtocol_finish_two hInv (fun _ => rfl) hDebtIn hColIn
      (by rw [hPoolDebt, hDMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hPoolCol, hCMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, by omega⟩)
      ⟨hColNN, hDebtNN, hColAltEq ▸ hAcctEq ▸ hOldA.2.2.1, hDebtAltEq ▸ hAcctEq ▸ hOldA.2.2.2⟩
      (hSwDebt ▸ (hSwInv req.debtTokenId hDebtIn).2) (hSwCol ▸ (hSwInv req.colTokenId hColIn).2)
      hCtrlDebt hCtrlCol
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | flash_loan caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hMktEq, hRecvC, hRecvS, hRecv5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, fee⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    have hP5 : st.addrs.poolId ∈ st.addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
    obtain ⟨_, _, _, hFeeNN, _, _, _, hPoolEq, _, _, hSlot, _⟩ :=
      poolFlashLoanFlow_reconciliation_and_conservation st.addrs caller st.env nextEnv req _ fee
        st.addrs.fiveParties hTok (st.addrs.fiveParties_nodup hDist) hP5 hRecv5 hFlow
    have hOldM := hMktInv req.tokenId hIn
    have hFlCtrlSw : sacBalOf req.tokenId nextEnv.state.store st.addrs.controllerId =
        sacBalOf req.tokenId st.env.state.store st.addrs.controllerId ∧
        sacBalOf req.tokenId nextEnv.state.store st.addrs.swapAggregatorId =
        sacBalOf req.tokenId st.env.state.store st.addrs.swapAggregatorId := by
      unfold poolFlashLoanFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨e1, h1, hF⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hF⟩ := result_bind_ok hF
      have hCond1 := requireCond_eq_ok hC1; rw [Bool.and_eq_true] at hCond1
      have hRecvP := (of_decide_eq_true hCond1.2).2.2.1
      obtain ⟨⟨ret, mid⟩, hInvF, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; obtain ⟨_, rfl⟩ := hR
      obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInvF
      obtain ⟨stPay, stCb, allowed, stAfterAllow, stAfterPull, s2,
          hPay, _, ⟨vCb, hCall⟩, _, hAllow, _, hPull, _, hSet, hCh⟩ := poolFlashLoanBody_ok_elim hRun
      subst hCh
      obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet; obtain ⟨_, hAllowStore⟩ := nestedSacAllowance_elim hAllow
      have hPayEff := (nestedSacTransfer_balance_effect hPay).2.2 hRecvP.symm
      have hPullEff := (nestedSacTransferFrom_balance_effect hPull).2.2 hRecvP
      have hCbOther : ∀ p, p ≠ req.receiverId → p ≠ st.addrs.poolId →
          sacBalOf req.tokenId stCb.store p = sacBalOf req.tokenId stPay.store p := by
        intro p hpR hpP; obtain ⟨stInner, hCbRun, rfl⟩ := flashCallback_unfold hCall
        unfold flashCallbackBody at hCbRun
        cases hCbKind : req.callback with
        | approveRepayment _ _ =>
          rw [hCbKind] at hCbRun; obtain ⟨⟨⟩, stApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
          dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hCbPure; obtain ⟨_, rfl⟩ := Prod.mk.inj hCbPure
          exact sacBalOf_eq_of_slot_eq ((nestedSacApprove_elim hApp).2.2 _ (by simp))
        | directPush _ =>
          rw [hCbKind] at hCbRun; obtain ⟨⟨⟩, stPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
          dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hCbPure; obtain ⟨_, rfl⟩ := Prod.mk.inj hCbPure
          exact ((nestedSacTransfer_balance_effect hPush).2.2 hRecvP).2.2 p hpR hpP
      have hParty : ∀ p, p ≠ req.receiverId → p ≠ st.addrs.poolId →
          sacBalOf req.tokenId s2.store p = sacBalOf req.tokenId st.env.state.store p := fun p hpR hpP => by
        rw [sacBalOf_eq_of_slot_eq (hSetSlot _ fun h => hTok.1 (congrArg Storage.Slot.contract h)),
          hPullEff.2.2 p hpR hpP, show sacBalOf req.tokenId stAfterAllow.store p =
            sacBalOf req.tokenId stCb.store p by simp [sacBalOf, hAllowStore],
          hCbOther p hpR hpP, hPayEff.2.2 p hpP hpR]
        exact requireAuth_preserves_sacBal h1 req.tokenId p
      exact ⟨hParty st.addrs.controllerId hRecvC.symm (dist_PC hDist).symm,
        hParty st.addrs.swapAggregatorId hRecvS.symm (dist_pairs hDist).2.1.2.1.symm⟩
    have hMOutEq : mOut = { req.market with cash := req.market.cash + fee, revenue := req.market.revenue + fee } := by
      unfold poolFlashLoanFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      rw [← hR.1.2]; exact hR.1.1.symm
    rw [hMOutEq]
    have hOther : ∀ tok ∈ st.tokens, tok ≠ req.tokenId →
        sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId ∧
        sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId = sacBalOf tok st.env.state.store st.addrs.swapAggregatorId ∧
        sacBalOf tok nextEnv.state.store st.addrs.controllerId = sacBalOf tok st.env.state.store st.addrs.controllerId :=
      fun tok hT hNe => other_bals_of_slot1 fun _ hP hC =>
        hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, hAcctInv⟩,
      rfl, rfl, rfl, fun tok _ => ?_, fun aid _ _ => ⟨rfl,
        hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
          (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))⟩⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPoolEq.2, hMktEq]; omega
      · simp only [updateFn, hEq, ↓reduceIte]; rw [(hOther tok hT hEq).1]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hFlCtrlSw.2]; exact hSwInv req.tokenId hIn
      · rw [(hOther tok hT hEq).2.1]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hFlCtrlSw.1]; exact hCtrlInv req.tokenId hIn
      · rw [(hOther tok hT hEq).2.2]; exact hCtrlInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq, hFeeNN]
      · simp [updateFn, hEq]
  | flash_position req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hDebtIn, hColIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq, hRecvS, hRecv5⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, debtMktOut, colMktOut, colDeposit, fee⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn; have hColTok := hTokDisj req.colTokenId hColIn
    have hP5 : st.addrs.poolId ∈ st.addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
    have hC5 : st.addrs.controllerId ∈ st.addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
    obtain ⟨_, hPosAmt, hLeCash, _, hDM1, hDM2, hDM3, _, _, hColPos, hCM1, hCM2, hCM3,
        hADebt, hACol, hADebtPos, hAColPos, _, hCtrlDebt, hCtrlCol, _, _, hSlot, _⟩ :=
      flashPositionFlow_accounting_conservation_and_isolation st.addrs (.contract st.addrs.userId)
        st.env nextEnv req aOut debtMktOut colMktOut colDeposit fee st.addrs.fiveParties
        hDist hDebtTok hColTok hTokDiff (st.addrs.fiveParties_nodup hDist) hP5 hC5 hRecv5 hFlow
    obtain ⟨hPoolDebt, hPoolCol, hSwDebt, hSwCol⟩ :=
      flashPositionFlow_pool_and_router_bals hDist hDebtTok hColTok hTokDiff hRecvS hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; have hOldCM := hMktInv req.colTokenId hColIn
    have hOldA := hAcctInv req.accountId
    have hExtras : debtMktOut.totalSupplied = req.debtMarket.totalSupplied ∧
        colMktOut.totalBorrowed = req.colMarket.totalBorrowed ∧
        aOut.collateralAlt = req.account.collateralAlt ∧ aOut.debtAlt = req.account.debtAlt := by
      unfold flashPositionFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      obtain ⟨rfl, rfl, rfl, _, _⟩ := (Prod.mk.inj (ok.injEq.mp hR)).1; exact ⟨rfl, rfl, rfl, rfl⟩
    exact stepProtocol_finish_two hInv (fun _ => rfl) hDebtIn hColIn
      (by rw [hPoolDebt, hDM1, hDM2, hDM3, hExtras.1, hDMktEq] at *; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hPoolCol, hCM1, hCM2, hCM3, hExtras.2.1, hCMktEq] at *; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hExtras.2.2.1, hExtras.2.2.2, hAcctEq] at *; exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩)
      (hSwDebt ▸ (hSwInv req.debtTokenId hDebtIn).2) (hSwCol ▸ (hSwInv req.colTokenId hColIn).2)
      hCtrlDebt hCtrlCol
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | multiply req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hDebtIn, hColIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, totalCol⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn; have hColTok := hTokDisj req.colTokenId hColIn
    obtain ⟨_, _, _, _, _, _, _, hCtrlDebt, hCtrlCol, hSlot, _⟩ :=
      multiplyFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee totalCol hDist hDebtTok hColTok hFlow
    obtain ⟨hDebtPos, hFeeNN, hFeeLt, hLeCash, hInitPos, hSwColNN, hTotColEq, hSfNN, hSfLe,
        hPoolDebt, hPoolCol, hSwDebt, hSwCol⟩ := multiplyFlow_pool_and_router_bals hDist hDebtTok hColTok hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; have hOldCM := hMktInv req.colTokenId hColIn
    have hOldSwD := hSwInv req.debtTokenId hDebtIn; have hOldSwC := hSwInv req.colTokenId hColIn
    have hOldA := hAcctInv req.accountId
    have hAOutEq : aOut = { req.account with collateral := req.account.collateral + totalCol, debt := req.account.debt + req.debtAmount } := by
      unfold multiplyFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, hTc⟩, _⟩ := hR; simp [hTc]
    exact stepProtocol_finish_two hInv (fun _ => rfl) hDebtIn hColIn
      (by rw [hPoolDebt, hDMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, by omega⟩)
      (by rw [hPoolCol, hTotColEq, hCMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAOutEq, hAcctEq] at *; dsimp only; exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩)
      (by rw [hSwDebt]; have := hOldSwD.2; omega) (by rw [hSwCol]; omega)
      hCtrlDebt hCtrlCol
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.2.1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | repay_with_collateral req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hColIn, hDebtIn, hTokDiff, hHub, hAidLt, hCMktEq, hDMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, excess⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hColTok := hTokDisj req.colTokenId hColIn; have hDebtTok := hTokDisj req.debtTokenId hDebtIn
    obtain ⟨_, _, _, _, _, _, _, _, hCtrlCol, hCtrlDebt, hSlot, _⟩ :=
      repayWithCollateralFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee excess hDist hColTok hDebtTok hFlow
    obtain ⟨hColPos, hColLeA, hColLeCash, hSwDNN, hSfNN, hSfLe, hPoolCol, hPoolDebt, hSwCol, hSwDebt⟩ :=
      repayWithCollateralFlow_pool_and_router_bals hDist hColTok hDebtTok hFlow
    have hOldCM := hMktInv req.colTokenId hColIn; have hOldDM := hMktInv req.debtTokenId hDebtIn
    have hOldSwC := hSwInv req.colTokenId hColIn; have hOldSwD := hSwInv req.debtTokenId hDebtIn
    have hOldA := hAcctInv req.accountId
    have hMinNN : 0 ≤ min req.swappedDebtOut req.account.debt := le_min hSwDNN.le (hAcctEq ▸ hOldA.2.1)
    have hAOutEq : aOut = { req.account with collateral := req.account.collateral - req.colAmount, debt := req.account.debt - min req.swappedDebtOut req.account.debt } := by
      unfold repayWithCollateralFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟨_, dOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hDO := (swapLeg_spec hDist hColTok hDebtTok hTokDiff hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hDO]
    exact stepProtocol_finish_two hInv (fun _ => rfl) hColIn hDebtIn
      (by rw [hPoolCol, hCMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hPoolDebt, hDMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAOutEq, hAcctEq] at *; dsimp only; exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩)
      (by rw [hSwCol]; have := hOldSwC.2; omega) (by rw [hSwDebt]; omega)
      hCtrlCol hCtrlDebt
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.2.1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | swap_collateral caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hOldIn, hNewIn, hTokDiff, hHub, hAidLt, hOMktEq, hNMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, newColOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hOldTok := hTokDisj req.oldColTokenId hOldIn; have hNewTok := hTokDisj req.newColTokenId hNewIn
    obtain ⟨_, _, _, _, _, _, _, hCtrlOld, hCtrlNew, hSlot, _⟩ :=
      swapCollateralFlow_conservation_no_stranded_and_isolation st.addrs caller st.env nextEnv req aOut swapFee newColOut hDist hOldTok hNewTok hFlow
    obtain ⟨hFromPos, hFromLeA, hFromLeCash, hSwNNN, hSfNN, hSfLe, rfl, hPoolOld, hPoolNew, hSwOld, hSwNew⟩ :=
      swapCollateralFlow_pool_and_router_bals hDist hOldTok hNewTok hFlow
    have hOldOM := hMktInv req.oldColTokenId hOldIn; have hOldNM := hMktInv req.newColTokenId hNewIn
    have hOldSwO := hSwInv req.oldColTokenId hOldIn; have hOldSwN := hSwInv req.newColTokenId hNewIn
    have hOldA := hAcctInv req.accountId
    have hAOutEq : aOut = { req.account with collateral := req.account.collateral - req.fromAmount, collateralAlt := req.account.collateralAlt + req.swappedNewColOut } := by
      unfold swapCollateralFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟨_, nOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hNO := (swapLeg_spec hDist hOldTok hNewTok hTokDiff hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hNO]
    exact stepProtocol_finish_two hInv (fun _ => rfl) hOldIn hNewIn
      (by rw [hPoolOld, hOMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hPoolNew, hNMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAOutEq, hAcctEq] at *; dsimp only; exact ⟨by omega, hOldA.2.1, by omega, hOldA.2.2.2⟩)
      (by rw [hSwOld]; have := hOldSwO.2; omega) (by rw [hSwNew]; omega)
      hCtrlOld hCtrlNew
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.2.1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hOldTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hNewTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | swap_debt req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hOldIn, hNewIn, hTokDiff, hHub, hAidLt, hOMktEq, hNMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, excess⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hOldTok := hTokDisj req.oldDebtTokenId hOldIn; have hNewTok := hTokDisj req.newDebtTokenId hNewIn
    obtain ⟨_, _, _, _, _, _, _, _, hCtrlNew, hCtrlOld, hSlot, _⟩ :=
      swapDebtFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee excess hDist hOldTok hNewTok hFlow
    obtain ⟨hNewPos, hFeeNN, hFeeLt, hLeCash, hSwONN, hSfNN, hSfLe, hPoolNew, hPoolOld, hSwNew, hSwOld⟩ :=
      swapDebtFlow_pool_and_router_bals hDist hOldTok hNewTok hFlow
    have hOldOM := hMktInv req.oldDebtTokenId hOldIn; have hOldNM := hMktInv req.newDebtTokenId hNewIn
    have hOldSwN := hSwInv req.newDebtTokenId hNewIn; have hOldSwO := hSwInv req.oldDebtTokenId hOldIn
    have hOldA := hAcctInv req.accountId
    have hMinNN : 0 ≤ min req.swappedOldDebtOut req.account.debt := le_min hSwONN.le (hAcctEq ▸ hOldA.2.1)
    have hAOutEq : aOut = { req.account with debt := req.account.debt - min req.swappedOldDebtOut req.account.debt, debtAlt := req.account.debtAlt + req.newDebtAmount } := by
      unfold swapDebtFlow at hFlow
      obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨⟨⟨_, oOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hOO := (swapLeg_spec hDist hNewTok hOldTok hTokDiff.symm hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hOO]
    exact stepProtocol_finish_two hInv (fun _ => rfl) hNewIn hOldIn
      (by rw [hPoolNew, hNMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, by omega⟩)
      (by rw [hPoolOld, hOMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAOutEq, hAcctEq] at *; dsimp only; exact ⟨hOldA.1, by omega, hOldA.2.2.1, by omega⟩)
      (by rw [hSwNew]; have := hOldSwN.2; omega) (by rw [hSwOld]; omega)
      hCtrlNew hCtrlOld
      (fun tok hT h1 h2 _ hP hC => hSlot _ (by simp [hP])
        (fun _ => slot_ne_of_contract_ne hC h1) (fun _ => slot_ne_of_contract_ne hC h2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).1)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.2.1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp)
        (fun _ h => hNewTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hOldTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | migrate_blend caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hHub, hAidLt, hAcctEq, hBlNeSw, hDebtLegsOk, hColLegsOk, hAllNodup⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, debtMkts, colMkts⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    unfold migrateBlendFlow at hFlow
    obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨dm, e2⟩, hDebt, hFlow⟩ := result_bind_ok hFlow; obtain ⟨⟨cm, e3⟩, hCol, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨e5, h5, hRetF⟩ := result_bind_ok hFlow
    simp only [ok.injEq, Prod.mk.injEq] at hRetF; obtain ⟨⟨rfl, hDm, hCm⟩, rfl⟩ := hRetF
    rw [List.nodup_append] at hAllNodup; obtain ⟨hDebtNodup, hColNodup, hDisjDC⟩ := hAllNodup
    have hE1MktInv : ∀ tok ∈ st.tokens, 0 ≤ (st.markets tok).cash ∧
        (st.markets tok).cash ≤ sacBalOf tok e1.state.store st.addrs.poolId ∧ 0 ≤ (st.markets tok).revenue ∧
        (st.markets tok).totalSupplied + (st.markets tok).revenue ≤ (st.markets tok).cash + (st.markets tok).totalBorrowed :=
      fun tok hT => by rw [requireAuth_preserves_sacBal h1]; exact hMktInv tok hT
    have hE1SwInv : ∀ tok ∈ st.tokens, 0 ≤ st.routerReserved tok ∧
        st.routerReserved tok ≤ sacBalOf tok e1.state.store st.addrs.swapAggregatorId :=
      fun tok hT => by rw [requireAuth_preserves_sacBal h1]; exact hSwInv tok hT
    obtain ⟨hDebtNN, hDebtMInv, hE2Sw, hE2Ctrl, hDebtNotIn, hE2Acct⟩ :=
      migrateDebtLegs_pool_inv hDist hBlNeSw hTokDisj hDebtNodup hDebtLegsOk hE1MktInv hE1SwInv hDebt
    have hColLegsOk1 : ∀ w ∈ req.withdrawLegs, w.tokenId ∈ st.tokens ∧ w.tokenId ≠ req.blendPoolId ∧
        w.market = updateMarketsPairs st.markets ((req.debtLegs.map (·.tokenId)).zip dm) w.tokenId := by
      intro w hw; have hw0 := hColLegsOk w hw
      exact ⟨hw0.1, hw0.2.1, by rw [hDebtNotIn w.tokenId (fun hD => hDisjDC w.tokenId hD w.tokenId (List.mem_map.mpr ⟨w, hw, rfl⟩) rfl), hw0.2.2]⟩
    obtain ⟨hColPos, hColMInv, hE3Sw, hE3Ctrl, hE3Acct⟩ :=
      migrateWithdrawLegs_pool_inv hDist hBlNeSw hTokDisj hColNodup hColLegsOk1
        (fun tok hT => (hDebtMInv tok hT).2) (fun tok hT => by rw [hE2Sw tok hT]; exact hE1SwInv tok hT) hCol
    obtain ⟨_, hTailBal, hTailSlot, _⟩ := commitAccountEmit_spec h4 h5
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hSumDebtNN : 0 ≤ (req.debtLegs.map (·.repayActual)).sum :=
      List.sum_nonneg fun x hx => by obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hx; exact hDebtNN d hd
    have hSumColNN : 0 ≤ (req.withdrawLegs.map (·.sweptAmount)).sum :=
      List.sum_nonneg fun x hx => by obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hx; exact le_of_lt (hColPos w hw)
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.poolId, ← hCm, ← hDm]; exact (hColMInv tok hT).2
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.swapAggregatorId, hE3Sw tok hT, hE2Sw tok hT, requireAuth_preserves_sacBal h1]
      exact hSwInv tok hT
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.controllerId, hE3Ctrl tok hT, hE2Ctrl tok hT, requireAuth_preserves_sacBal h1]
      exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · rw [← hCm, ← hDm]; exact ⟨(hDebtMInv tok hT).1 ▸ (hColMInv tok hT).1 ▸ le_refl _, le_refl _⟩
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      refine ⟨by simp [updateFn, Ne.symm hTouch], ?_⟩
      rw [hTailSlot _ (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hTouch (congrArg Storage.Slot.key h).symm),
        hE3Acct aid, hE2Acct aid, HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]
  | swap_aggregator req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hOut, hTrP, hTrC, hRecP, hRecC, hVenP, hVenC, hTr6, hRec6, hVen6, hPrevEq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨staticFee, refFee, payout⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTokIn := hTokDisj req.tokenIn hIn; have hTokOut := hTokDisj req.tokenOut hOut
    have hSw6 : st.addrs.swapAggregatorId ∈ st.addrs.allParties := by simp [ProtocolAddrs.allParties]
    obtain ⟨_, _, _, _, _, _, _, hSfNN, hRfNN, _, _, _, _, _, _, hSwIn, hSwOut, _, hSlot⟩ :=
      swapAggregatorReserve_conservation_and_bounds st.addrs st.env nextEnv req staticFee refFee payout
        st.addrs.allParties hTokIn hTokOut hDist hTr6 hRec6 hSw6 hVen6 hFlow
    obtain ⟨hOtherBals, hAcctSlot⟩ :=
      swapAggregatorReserve_other_bals_and_slots hDist hTokIn hTokOut hTrP hTrC hRecP hRecC hVenP hVenC hFlow
    have hOldSwO := hSwInv req.tokenOut hOut
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, hAcctInv⟩,
      rfl, rfl, rfl, fun tok _ => ?_, fun aid _ _ => ⟨rfl, hAcctSlot aid⟩⟩
    · rw [(hOtherBals tok (hTokDisj tok hT)).1]; exact hMktInv tok hT
    · by_cases hEqO : tok = req.tokenOut
      · subst hEqO; simp only [updateFn, ↓reduceIte]; rw [hSwOut]; exact ⟨by omega, by omega⟩
      · simp only [updateFn, hEqO, ↓reduceIte]
        by_cases hEqI : tok = req.tokenIn
        · subst hEqI; rw [hSwIn]; exact hSwInv req.tokenIn hIn
        · rw [sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
            (fun _ h => hEqI (congrArg Storage.Slot.contract h))
            (fun _ h => hEqO (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h)))]; exact hSwInv tok hT
    · rw [(hOtherBals tok (hTokDisj tok hT)).2]; exact hCtrlInv tok hT
    · by_cases hEqO : tok = req.tokenOut
      · subst hEqO; simp only [updateFn, ↓reduceIte]; exact ⟨le_refl _, by omega⟩
      · simp [updateFn, hEqO]
  | defindex_deposit req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, _, _, _, _, hPoolBal, hSlot⟩ :=
      defindexDepositFlow_conservation_and_isolation st.addrs st.env nextEnv req mOut aOut hDist hTok hFlow
    obtain ⟨hCtrlBal, hSwBal⟩ := defindexDeposit_pool_ctrl_router hDist hTok hFlow
    have hMA : mOut = { req.market with cash := req.market.cash + req.amount, totalSupplied := req.market.totalSupplied + req.amount } ∧
        aOut = { req.account with collateral := req.account.collateral + req.amount } := by
      unfold defindexDepositFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.symm⟩
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hMA.1, hPoolBal, hMktEq]; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hMA.2, hAcctEq]; dsimp only; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩)
      hSwBal hCtrlBal
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.2.2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_DC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))
  | defindex_withdraw vault req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, _⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut, isFull, actualPaid⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPaidPos, hLeCol, hLeCash, rfl, rfl, hPoolBal, hCtrlBal, hSwBal, hSlot⟩ :=
      defindexWithdrawBounded_pool_ctrl_router hDist hTok hRecP hRecC hRecS hFlow
    have hOldM := hMktInv req.tokenId hIn; have hOldA := hAcctInv req.accountId
    exact stepProtocol_finish_one hInv (fun _ => rfl) hIn
      (by rw [hPoolBal, hMktEq] at *; dsimp only; exact ⟨by omega, by omega, by omega, by omega, le_refl _⟩)
      (by rw [hAcctEq] at *; dsimp only; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩)
      hSwBal hCtrlBal
      (fun tok hT hNe _ hP hC => hSlot _ (by simp [hP]) (fun _ => slot_ne_of_contract_ne hC hNe)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).1) (hC ▸ (hTokDisj tok hT).2.2.2)
        (slot_ne_of_contract_ne hC (hTokDisj tok hT).2.1))
      (fun aid hLt2 hNe => hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h)) (dist_DC hDist).symm
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hLt2 hNe (congrArg Storage.Slot.key h).symm))

theorem noExternalDrain_trace_induction (st0 stN : ProtocolState) (steps : List ProtocolStep)
    (hInv0 : GlobalSolvencyInv st0)
    (hTrace : runProtocolTrace st0 steps = ok stN) :
    GlobalSolvencyInv stN ∧
    stN.addrs = st0.addrs ∧
    stN.tokens = st0.tokens ∧
    stN.preExistingCtrl = st0.preExistingCtrl ∧
    (∀ tok ∈ st0.tokens,
      (st0.markets tok).revenue ≤ (stN.markets tok).revenue ∧
      st0.routerReserved tok ≤ stN.routerReserved tok ∧
      stN.routerReserved tok ≤ sacBalOf tok stN.env.state.store st0.addrs.swapAggregatorId ∧
      st0.preExistingCtrl tok ≤ sacBalOf tok stN.env.state.store st0.addrs.controllerId ∧
      (stN.markets tok).cash ≤ sacBalOf tok stN.env.state.store st0.addrs.poolId ∧
      (stN.markets tok).totalSupplied + (stN.markets tok).revenue ≤
        (stN.markets tok).cash + (stN.markets tok).totalBorrowed) ∧
    (∀ aid, aid < 2^64 → (∀ s ∈ steps, s.touchesAccount aid = false) →
      stN.accounts aid = st0.accounts aid ∧
      stN.env.state.store ⟨st0.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        st0.env.state.store ⟨st0.addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  induction steps generalizing st0 stN with
  | nil =>
    simp only [runProtocolTrace, ok.injEq] at hTrace; subst hTrace
    exact ⟨hInv0, rfl, rfl, rfl, fun tok hT => ⟨le_refl _, le_refl _, (hInv0.2.2.2.2.1 tok hT).2, hInv0.2.2.2.2.2.1 tok hT,
      (hInv0.2.2.2.1 tok hT).2.1, (hInv0.2.2.2.1 tok hT).2.2.2⟩, fun _ _ _ => ⟨rfl, rfl⟩⟩
  | cons s rest ih =>
    unfold runProtocolTrace at hTrace
    obtain ⟨st1, hStep, hRest⟩ := result_bind_ok hTrace
    obtain ⟨hInv1, hA1, hT1, hC1, hMon1, hUnt1⟩ := stepProtocol_preserves_inv st0 st1 s hInv0 hStep
    obtain ⟨hInvN, hAN, hTN, hCN, hMonN, hUntN⟩ := ih st1 stN hInv1 hRest
    refine ⟨hInvN, hAN.trans hA1, hTN.trans hT1, hCN.trans hC1, fun tok hT => ?_, fun aid hAidLt hNone => ?_⟩
    · have hM1 := hMon1 tok hT; have hMN := hMonN tok (hT1 ▸ hT)
      rw [← hA1, ← hC1]
      exact ⟨hM1.1.trans hMN.1, hM1.2.trans hMN.2.1, hMN.2.2.1, hMN.2.2.2.1, hMN.2.2.2.2.1, hMN.2.2.2.2.2⟩
    · have hU1 := hUnt1 aid hAidLt (hNone s (by simp))
      have hUN := hUntN aid hAidLt fun s' hs' => hNone s' (by simp [hs'])
      rw [hA1] at hUN; exact ⟨hUN.1.trans hU1.1, hUN.2.trans hU1.2⟩

end MasterNoExternalDrain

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
  if slot = ContractTtl.slot (.instance wTokA) ∨ slot = ContractTtl.slot (.instance wTokB) then
    some ⟨.instance .stellarAsset, some 600000⟩
  else none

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

private def wMkAuth (frames : List (Auth.Invocation RuntimeVal)) (it : InvokerAuth.TrackerSet) : SourceAccountAuth.State :=
  { source := wUser, frames := frames, trackers := [], invokerTrackers := it }

private def wAuthWithGrants (currentCid invokerCid : Auth.ContractId) (func : String)
    (grants : List (Auth.Tree RuntimeVal)) : SourceAccountAuth.State :=
  (wMkAuth [⟨invokerCid, "caller", []⟩] (grants.map (InvokerAuth.Tracker.start invokerCid))).pushFrame ⟨currentCid, func, []⟩

private def wEnv (currentCid invokerCid : Auth.ContractId) (func : String)
    (grants : List (Auth.Tree RuntimeVal)) : EnvState :=
  { ctx := wCtx currentCid,
    state := { store := wStore, auth := wAuthWithGrants currentCid invokerCid func grants,
               contractTtl := wContractTtl, events := #[], signedAuthorization := none } }

private def wTransferGrant (tok src dst : Auth.ContractId) (amt : Int) : Auth.Tree RuntimeVal :=
  .node ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩ []

private def wMarket : PoolMarketState :=
  { cash := 50000, totalSupplied := 50000, totalBorrowed := 0, revenue := 0,
    supplyIndex := 105 * 10^25, borrowIndex := 10^27, flashloanFeeBps := 50, isFlashloanable := true }

private def wAccount : AccountPositionState :=
  { owner := wUser, collateral := 0, debt := 0, collateralAlt := 0, debtAlt := 0,
    ltvBps := 7500, ltBps := 8000, colPrice := 1, debtPrice := 1, colAltPrice := 1, debtAltPrice := 1 }

private theorem wAddrs_distinct : wAddrs.Distinct := by
  unfold ProtocolAddrs.Distinct ProtocolAddrs.allParties wAddrs wUser wPool wCtrl wSwap wFeeR wDefx; decide

private theorem wTokA_disjoint : TokenDisjointFromContracts wAddrs wTokA := by
  unfold TokenDisjointFromContracts wAddrs wTokA wPool wCtrl wSwap wDefx; decide

private theorem wTokB_disjoint : TokenDisjointFromContracts wAddrs wTokB := by
  unfold TokenDisjointFromContracts wAddrs wTokB wPool wCtrl wSwap wDefx; decide

local macro "w_party" : tactic => `(tactic| simp [ProtocolAddrs.allParties, wAddrs])
local macro "w_fits" : tactic =>
  `(tactic| (simp only [updateBal, wInitBal, SacContractBalance.Fits, wUser, wPool, wCtrl, wSwap, wFeeR, wDefx]; decide))

private theorem es_bind {α β : Type} (m : ExceptT HostError (StateM LedgerState.State) α)
    (k : α → ExceptT HostError (StateM LedgerState.State) β) (st st' : LedgerState.State) (a : α)
    (hm : m.run st = (.ok a, st')) : (m >>= k).run st = (k a).run st' := by
  show StateT.run (ExceptT.mk (StateT.bind m.run (ExceptT.bindCont _))) st = _
  dsimp only [StateT.run, ExceptT.mk, StateT.bind]; rw [hm]; rfl

private theorem es_get {β : Type} (k : LedgerState.State → ExceptT HostError (StateM LedgerState.State) β)
    (st : LedgerState.State) : (getHostState >>= k).run st = (k st).run st := rfl

private theorem es_cond {β : Type} {c : Bool} (hc : c = true) (code : UInt32)
    (k : Unit → ExceptT HostError (StateM LedgerState.State) β) (st : LedgerState.State) :
    (requireHostCond c code >>= k).run st = (k ()).run st := by rw [hc]; rfl

private theorem es_pure {α β : Type} (a : α) (k : α → ExceptT HostError (StateM LedgerState.State) β)
    (st : LedgerState.State) : (pure a >>= k).run st = (k a).run st := rfl

private theorem es_if_true {α β : Type} {P : Prop} [Decidable P] (hp : P)
    {t e : ExceptT HostError (StateM LedgerState.State) α}
    (k : α → ExceptT HostError (StateM LedgerState.State) β) (st st' : LedgerState.State) (a : α)
    (ht : t.run st = (.ok a, st')) : ((if P then t else e) >>= k).run st = (k a).run st' := by
  rw [ite_eq_left hp]; exact es_bind t k st st' a ht

private theorem wCtx_permissive (cid tok : Auth.ContractId) :
    PermissiveCtx (withContractCtx (wCtx cid) tok) tok 600000 :=
  ⟨rfl, fun _ => rfl, fun _ => rfl, by show wTime.sequence.toNat + 501120 < (600000 : UInt32).toNat; unfold wTime; decide⟩

private theorem wStore_sacSlot (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (owner : Auth.ContractId) (hIn : owner ∈ wAddrs.allParties) :
    wStore ⟨tok, .persistent, SacContractBalance.key owner⟩ =
      some ⟨SacContractBalance.encode ⟨wInitBal owner, true, false⟩, some 600000⟩ ∧
    SacContractBalance.Fits (wInitBal owner) := by
  have hOwn : owner = wUser ∨ owner = wPool ∨ owner = wCtrl ∨ owner = wSwap ∨ owner = wFeeR ∨ owner = wDefx := by
    simpa [ProtocolAddrs.allParties, wAddrs] using hIn
  have hKeyNe : ∀ a b : Auth.ContractId, a ≠ b → SacContractBalance.key a ≠ SacContractBalance.key b :=
    fun _ _ hNe hEq => hNe (SacContractBalance.key_injective hEq)
  refine ⟨?_, by rcases hOwn with rfl | rfl | rfl | rfl | rfl | rfl <;> w_fits⟩
  rcases hOwn with rfl | rfl | rfl | rfl | rfl | rfl <;> simp [wStore, hTok,
    hKeyNe wPool wUser (by decide), hKeyNe wCtrl wUser (by decide), hKeyNe wCtrl wPool (by decide),
    hKeyNe wSwap wUser (by decide), hKeyNe wSwap wPool (by decide), hKeyNe wSwap wCtrl (by decide),
    hKeyNe wFeeR wUser (by decide), hKeyNe wFeeR wPool (by decide), hKeyNe wFeeR wCtrl (by decide),
    hKeyNe wFeeR wSwap (by decide), hKeyNe wDefx wUser (by decide), hKeyNe wDefx wPool (by decide),
    hKeyNe wDefx wCtrl (by decide), hKeyNe wDefx wSwap (by decide), hKeyNe wDefx wFeeR (by decide)]

private theorem wStore_wellFormed (tok : Auth.ContractId) (hTok : tok = wTokA ∨ tok = wTokB)
    (st : LedgerState.State) (hNoS : st.signedAuthorization = none)
    (hStore : st.store = wStore) (hTtl : st.contractTtl = wContractTtl) :
    WellFormedSacToken tok wAddrs.allParties 600000 st wInitBal :=
  ⟨hNoS, by rw [hTtl]; rcases hTok with rfl | rfl <;> simp [wContractTtl],
   fun cid ref => by
     rw [hStore]; by_cases hC : cid = wTokA ∨ cid = wTokB <;>
       simp [wStore, hC, SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue, SacContractBalance.key],
   fun ref => by rw [hTtl]; simp [wContractTtl, ContractTtl.slot],
   by rw [hStore]; rcases hTok with rfl | rfl <;> simp [wStore],
   by
     have hNe : SacMetadata.metadataKey ≠ SacMetadata.assetKey := by
       simp [SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue]
     rw [hStore]; rcases hTok with rfl | rfl <;> simp [wStore, hNe],
   fun owner hIn => by rw [hStore]; exact wStore_sacSlot tok hTok owner hIn⟩

private theorem sacBalOf_of_wf {tok : Auth.ContractId} {parties : List Auth.ContractId}
    {ttl : UInt32} {st : LedgerState.State} {bals : Auth.ContractId → Int}
    (hWf : WellFormedSacToken tok parties ttl st bals) {owner : Auth.ContractId} (hIn : owner ∈ parties) :
    sacBalOf tok st.store owner = bals owner := by
  obtain ⟨hSlot, hFits⟩ := hWf.hasBal owner hIn
  have hVal : Storage.valueAt st.store ⟨tok, .persistent, SacContractBalance.key owner⟩ =
      some (SacContractBalance.encode ⟨bals owner, true, false⟩) := by simp [Storage.valueAt, hSlot]
  simp [sacBalOf, hVal, SacContractBalance.decode_encode ⟨bals owner, true, false⟩ hFits]

private theorem sumBalances_of_wf {tok : Auth.ContractId} {parties : List Auth.ContractId}
    {ttl : UInt32} {st : LedgerState.State} {bals : Auth.ContractId → Int} {ps : List Auth.ContractId}
    (hWf : WellFormedSacToken tok parties ttl st bals) (hSub : ∀ p ∈ ps, p ∈ parties) :
    sumBalances tok st.store ps = (ps.map bals).sum := by
  induction ps with
  | nil => rfl
  | cons p rest ih =>
    simp [sumBalances, sacBalOf_of_wf hWf (hSub p List.mem_cons_self), ih fun q hq => hSub q (List.mem_cons_of_mem p hq)]

private structure WitnessStInv (st : LedgerState.State) (frames : List (Auth.Invocation RuntimeVal))
    (it : InvokerAuth.TrackerSet) (balsA balsB : Auth.ContractId → Int) : Prop where
  authEq : st.auth = wMkAuth frames it
  ttlEq : st.contractTtl = wContractTtl
  wfA : WellFormedSacToken wTokA wAddrs.allParties 600000 st balsA
  wfB : WellFormedSacToken wTokB wAddrs.allParties 600000 st balsB

private theorem WitnessStInv.noSigned {st fr it bA bB} (h : WitnessStInv st fr it bA bB) :
    st.signedAuthorization = none := h.wfA.noSigned

private theorem WitnessStInv.balA {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    {owner : Auth.ContractId} (hIn : owner ∈ wAddrs.allParties) : sacBalOf wTokA st.store owner = bA owner :=
  sacBalOf_of_wf h.wfA hIn

private theorem WitnessStInv.balB {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    {owner : Auth.ContractId} (hIn : owner ∈ wAddrs.allParties) : sacBalOf wTokB st.store owner = bB owner :=
  sacBalOf_of_wf h.wfB hIn

private theorem WitnessStInv.pushFrame {st fr it bA bB} (h : WitnessStInv st fr it bA bB) (f : Auth.Invocation RuntimeVal) :
    WitnessStInv (LedgerState.pushAuthFrame f st) (f :: fr) (InvokerAuth.pushTrackers it f) bA bB :=
  have hNoS : (LedgerState.pushAuthFrame f st).signedAuthorization = none := by simp [LedgerState.pushAuthFrame, h.noSigned]
  ⟨by simp [LedgerState.pushAuthFrame, h.authEq, wMkAuth, SourceAccountAuth.State.pushFrame], h.ttlEq,
   ⟨hNoS, h.wfA.ttlLive, h.wfA.noRef, h.wfA.noRefTtl, h.wfA.hasAsset, h.wfA.hasMeta, h.wfA.hasBal⟩,
   ⟨hNoS, h.wfB.ttlLive, h.wfB.noRef, h.wfB.noRefTtl, h.wfB.hasAsset, h.wfB.hasMeta, h.wfB.hasBal⟩⟩

private theorem WitnessStInv.popFrame {st fr it bA bB} (h : WitnessStInv st fr it bA bB) :
    WitnessStInv (LedgerState.popAuthFrame st) (fr.drop 1) (InvokerAuth.popTrackers it) bA bB :=
  have hNoS : (LedgerState.popAuthFrame st).signedAuthorization = none := by simp [LedgerState.popAuthFrame, h.noSigned]
  ⟨by simp [LedgerState.popAuthFrame, h.authEq, wMkAuth, SourceAccountAuth.State.popFrame], h.ttlEq,
   ⟨hNoS, h.wfA.ttlLive, h.wfA.noRef, h.wfA.noRefTtl, h.wfA.hasAsset, h.wfA.hasMeta, h.wfA.hasBal⟩,
   ⟨hNoS, h.wfB.ttlLive, h.wfB.noRef, h.wfB.noRefTtl, h.wfB.hasAsset, h.wfB.hasMeta, h.wfB.hasBal⟩⟩

private theorem wf_of_other_slot {tok cid : Auth.ContractId} {k : RuntimeVal} {st0 st1 : LedgerState.State} {bals : Auth.ContractId → Int}
    (hWf : WellFormedSacToken tok wAddrs.allParties 600000 st0 bals) (hNoS : st1.signedAuthorization = none)
    (hTtl : st1.contractTtl = st0.contractTtl) (hNe : tok ≠ cid) (hNotExec : ∀ ref, k ≠ .executableTag ref)
    (hOther : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal, slot ≠ ⟨cid, .persistent, k⟩ → st1.store slot = st0.store slot) :
    WellFormedSacToken tok wAddrs.allParties 600000 st1 bals :=
  hWf.of_other_contract_store hNoS hTtl
    (fun c ref => by rw [hOther _ fun h => by injection h with _ _ hK; exact hNotExec ref hK.symm]; exact hWf.noRef c ref)
    (fun slot hS => hOther slot fun h => hNe (by rw [← hS, h]))

private theorem consumeFirst_cons_of_singleton {α β : Type} (step : α → Option (β × α))
    (head next : α) (tail : List α) (hSing : Auth.consumeFirst step [head] = some [next]) :
    Auth.consumeFirst step (head :: tail) = some (next :: tail) := by
  change (match step head with | some (_, n) => some [n] | none => none) = some [next] at hSing
  change (match step head with | some (_, n) => some (n :: tail) | none => _) = some (next :: tail)
  cases h : step head with
  | none => simp [h] at hSing
  | some p => simp [h] at hSing ⊢; exact hSing

private theorem nestedSacTransfer_grant_any_ok {ctx : LedgerState.Context} {tok : Auth.ContractId} {st : LedgerState.State}
    {bals : Auth.ContractId → Int} (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)} {pre post : InvokerAuth.TrackerSet}
    (hCtx : PermissiveCtx (withContractCtx ctx tok) tok 600000) (hWf : WellFormedSacToken tok wAddrs.allParties 600000 st bals)
    (hReentry : LedgerState.reentryDistance st.auth.frames tok = none) (hFrames : st.auth.frames = inv :: rest)
    (hIndirect : inv.contract ≠ src) (hTokNeSrc : tok ≠ src)
    (hTrackers : st.auth.invokerTrackers = pre ++ ⟨src, ⟨wTransferGrant tok src dst amt, [], parents⟩⟩ :: post)
    (hSkip : ∀ t ∈ pre, t.grantor ≠ src) (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt)) (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    ∃ st', (nestedSacTransfer ctx tok (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WellFormedSacToken tok wAddrs.allParties 600000 st' (updateBal bals src dst amt) ∧
      st'.auth = { st.auth with invokerTrackers := InvokerAuth.expire (pre ++ ⟨src, ⟨wTransferGrant tok src dst amt, [[]], parents⟩⟩ :: post) } ∧
      st'.contractTtl = st.contractTtl ∧ st'.signedAuthorization = none ∧
      (∀ slot : Storage.Slot Auth.ContractId RuntimeVal, slot.contract ≠ tok → st'.store slot = st.store slot) := by
  let curInv : Auth.Invocation RuntimeVal := ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
  let entered := LedgerState.pushAuthFrame curInv st
  have hNoSignedE : entered.signedAuthorization = none := by simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedSacToken tok wAddrs.allParties 600000 entered bals :=
    ⟨hNoSignedE, hWf.ttlLive, hWf.noRef, hWf.noRefTtl, hWf.hasAsset, hWf.hasMeta, hWf.hasBal⟩
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  let gRoot := wTransferGrant tok src dst amt
  let pushedHead : InvokerAuth.Tracker := ⟨src, ⟨gRoot, [], ⟨curInv, none⟩ :: parents⟩⟩
  let matchedHead : InvokerAuth.Tracker := ⟨src, ⟨gRoot, [[]], ⟨curInv, some []⟩ :: parents⟩⟩
  let enteredSing : LedgerState.State := { entered with auth := { entered.auth with invokerTrackers := [pushedHead] } }
  have hCurCallT : curInv.isContractCall = true := by simp [curInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]
  have hSingAuth := authorize_grant_suffix enteredSing src (withContractCtx ctx tok)
    hNoSignedE hEnteredFrames hIndirect hCurCallT hTokNeSrc (pre := []) (tracker := pushedHead)
    rfl (fun _ ht => by simp at ht) rfl rfl rfl rfl hParents
  have hInvF : (inv.isContractCall && inv.contract == src) = false := by simp [beq_false_of_ne hIndirect]
  have hTrySing : InvokerAuth.consumeFirst (some tok) src Auth.Args.current [pushedHead] = some [matchedHead] := by
    simp only [StellarAsset.authorize, LedgerState.authorizeAddressOpt, StellarAsset.Address.toStrKey,
      hNoSignedE, enteredSing, SourceAccountAuth.authorizeContract, InvokerAuth.tryAuthorize,
      hEnteredFrames, hInvF, Bool.false_eq_true, ↓reduceIte, Auth.Invocation.contractFrame?, hCurCallT, curInv] at hSingAuth
    cases hC : InvokerAuth.consumeFirst (some tok) src Auth.Args.current [pushedHead] with
    | none => simp [hC, Except.map, Except.mapError] at hSingAuth
    | some ts =>
      simp only [hC, Except.map, Except.mapError, Except.ok.injEq] at hSingAuth
      simpa [matchedHead] using congrArg (fun s : LedgerState.State => s.auth.invokerTrackers) hSingAuth
  have hEnteredTrackers : entered.auth.invokerTrackers = (pre.map (·.push curInv)) ++ (pushedHead :: post.map (·.push curInv)) := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hTrackers,
      InvokerAuth.pushTrackers, pushedHead, InvokerAuth.Tracker.push, Auth.Tracker.push, gRoot]
  have hSkipE : ∀ t ∈ pre.map (·.push curInv), t.grantor ≠ src := fun t ht => by
    obtain ⟨t0, ht0, rfl⟩ := List.mem_map.mp ht; exact hSkip t0 ht0
  have hTryAll : InvokerAuth.consumeFirst (some tok) src Auth.Args.current entered.auth.invokerTrackers =
      some ((pre.map (·.push curInv)) ++ (matchedHead :: post.map (·.push curInv))) := by
    rw [hEnteredTrackers]; exact consumeFirst_append_of_skip hSkipE (consumeFirst_cons_of_singleton _ pushedHead matchedHead _ hTrySing)
  have hAuthE : StellarAsset.authorize entered (.contract src) (some (withContractCtx ctx tok)) =
      .ok { entered with auth := { entered.auth with invokerTrackers := (pre.map (·.push curInv)) ++ (matchedHead :: post.map (·.push curInv)) } } := by
    simp only [StellarAsset.authorize, LedgerState.authorizeAddressOpt, StellarAsset.Address.toStrKey,
      hNoSignedE, SourceAccountAuth.authorizeContract, InvokerAuth.tryAuthorize,
      hEnteredFrames, hInvF, Bool.false_eq_true, ↓reduceIte, Auth.Invocation.contractFrame?, hCurCallT, curInv, hTryAll, Except.map, Except.mapError]
  obtain ⟨st1, hTr, hWf1, hAuth1, hTtl1, hNoS1, _, hOther1⟩ :=
    stellarTransfer_wellFormed_ok hCtx hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hBody : (LedgerState.liftExcept fun s => Except.map (RuntimeVal.void, ·)
      (StellarAsset.transfer (withContractCtx ctx tok) s (.contract src) (.contract dst) none amt)).run entered =
      (.ok .void, st1) := by simp only [LedgerState.liftExcept, ExceptT.run, hTr]; rfl
  have hCall := ledgerCall_ok (by simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry) hBody
  have hPopHead : matchedHead.pop = ⟨src, ⟨gRoot, [[]], parents⟩⟩ := by simp [matchedHead, InvokerAuth.Tracker.pop, Auth.Tracker.pop]
  have hPopAuth : (LedgerState.popAuthFrame st1).auth =
      { st.auth with invokerTrackers := InvokerAuth.expire (pre ++ ⟨src, ⟨gRoot, [[]], parents⟩⟩ :: post) } := by
    dsimp only [LedgerState.popAuthFrame, SourceAccountAuth.State.popFrame, entered, LedgerState.pushAuthFrame,
      SourceAccountAuth.State.pushFrame, InvokerAuth.popTrackers] at *
    rw [hAuth1]; simp only [List.drop_succ_cons, List.drop_zero, List.map_append, List.map_cons, List.map_map,
      Function.comp_def, InvokerAuth.Tracker.pop_push, Auth.Tracker.pop_push, List.map_id', hPopHead, gRoot]
  have hPopNoS : (LedgerState.popAuthFrame st1).signedAuthorization = none := by simp [LedgerState.popAuthFrame, hNoS1]
  refine ⟨LedgerState.popAuthFrame st1, ?_,
    ⟨hPopNoS, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl, hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩,
    hPopAuth, hTtl1, hPopNoS, hOther1⟩
  unfold nestedSacTransfer ExceptT.run; dsimp only [StellarAsset.Address.value]; rw [hCall]

private theorem WitnessStInv.stepNestedRequireAuth {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid caller : Auth.ContractId) {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hFrames : fr = cur :: inv :: rest) (hIsCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    (nestedRequireAuth (wCtx cid) (.contract caller)).run st = (.ok (), st) := by
  have hReq := requireAuth_direct_invoker ⟨wCtx cid, st⟩ caller h.noSigned (by rw [h.authEq, wMkAuth]; exact hFrames) hIsCall hWho
  unfold HostBridge.requireAuth HostBridge.liftHost at hReq
  cases hA : LedgerState.authorizeAddress (wCtx cid) st (StellarAsset.Address.contract caller).toStrKey with
  | error _ => simp [hA, Except.map] at hReq
  | ok st' =>
    simp only [hA, Except.map, ok.injEq] at hReq
    have hEq : st' = st := congrArg EnvState.state hReq; subst hEq
    simp [nestedRequireAuth, ExceptT.run, hA]

private theorem WitnessStInv.stepNestedStorageSet {Key Value DecodeError : Type} {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid target : Auth.ContractId) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (val : Value) (hNeA : wTokA ≠ target) (hNeB : wTokB ≠ target)
    (hNotExec : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ st', (nestedStorageSet (wCtx cid) target codec key val).run st = (.ok (), st') ∧
      WitnessStInv st' fr it bA bB ∧
      (∃ ttl, st'.store ⟨target, .persistent, codec.encodeKey key⟩ = some ⟨codec.encodeValue val, ttl⟩) ∧
      (∀ s, s ≠ ⟨target, .persistent, codec.encodeKey key⟩ → st'.store s = st.store s) := by
  have hSet := nestedStorageSet_ok (wCtx cid) st target codec key val (fun _ => rfl)
  let slot : Storage.Slot Auth.ContractId RuntimeVal := ⟨target, .persistent, codec.encodeKey key⟩
  let ttl := match st.store slot with | some p => p.liveUntilLedger | none => (withContractCtx (wCtx cid) target).storage.ttlForNewEntry .persistent
  let st' : LedgerState.State := { st with store := Storage.updateSlot st.store slot (some ⟨codec.encodeValue val, ttl⟩) }
  have hOther : ∀ s, s ≠ slot → st'.store s = st.store s := fun s hNe => by
    simp only [st', Storage.updateSlot]; exact ite_eq_right_iff.mpr fun hEq => absurd hEq hNe
  exact ⟨st', hSet, ⟨h.authEq, h.ttlEq, wf_of_other_slot h.wfA h.noSigned rfl hNeA hNotExec hOther,
    wf_of_other_slot h.wfB h.noSigned rfl hNeB hNotExec hOther⟩, ⟨ttl, by simp [st', slot]⟩, hOther⟩

private theorem WitnessStInv.stepNestedTransferDirect {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (isA : Bool) (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hReentry : LedgerState.reentryDistance fr (cond isA wTokA wTokB) = none)
    (hFrames : fr = inv :: rest) (hInvCall : inv.isContractCall = true) (hInvSrc : inv.contract = src)
    (hExp : InvokerAuth.expire it = it) (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ (cond isA bA bB) src)
    (hFitsSrc : SacContractBalance.Fits ((cond isA bA bB) src - amt)) (hFitsDst : SacContractBalance.Fits ((cond isA bA bB) dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) (cond isA wTokA wTokB) (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr it (cond isA (updateBal bA src dst amt) bA) (cond isA bB (updateBal bB src dst amt)) ∧
      (∀ s, s.contract ≠ cond isA wTokA wTokB → st'.store s = st.store s) := by
  cases isA
  · obtain ⟨st', hTr, hWfB', hAuth', hTtl', hNoS', hOther⟩ :=
      nestedSacTransfer_direct_ok (ctx := wCtx cid) src dst amt (wCtx_permissive cid wTokB) h.wfB
        (by rw [h.authEq]; exact hReentry) (by rw [h.authEq]; exact hFrames) hInvCall hInvSrc (by rw [h.authEq]; exact hExp)
        hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨st', hTr, ⟨hAuth'.trans h.authEq, hTtl'.trans h.ttlEq,
      (h.wfA.withAuth st'.auth).of_other_contract_store hNoS' hTtl' hWfB'.noRef fun s hS => hOther s (by rw [hS]; decide), hWfB'⟩, hOther⟩
  · obtain ⟨st', hTr, hWfA', hAuth', hTtl', hNoS', hOther⟩ :=
      nestedSacTransfer_direct_ok (ctx := wCtx cid) src dst amt (wCtx_permissive cid wTokA) h.wfA
        (by rw [h.authEq]; exact hReentry) (by rw [h.authEq]; exact hFrames) hInvCall hInvSrc (by rw [h.authEq]; exact hExp)
        hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨st', hTr, ⟨hAuth'.trans h.authEq, hTtl'.trans h.ttlEq, hWfA',
      (h.wfB.withAuth st'.auth).of_other_contract_store hNoS' hTtl' hWfA'.noRef fun s hS => hOther s (by rw [hS]; decide)⟩, hOther⟩

private theorem WitnessStInv.stepNestedTransferGrant {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (isA : Bool) (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)} {pre post : InvokerAuth.TrackerSet}
    (hReentry : LedgerState.reentryDistance fr (cond isA wTokA wTokB) = none)
    (hFrames : fr = inv :: rest) (hIndirect : inv.contract ≠ src) (hTokNeSrc : cond isA wTokA wTokB ≠ src)
    (hTrackers : it = pre ++ ⟨src, ⟨wTransferGrant (cond isA wTokA wTokB) src dst amt, [], parents⟩⟩ :: post)
    (hSkip : ∀ t ∈ pre, t.grantor ≠ src) (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ (cond isA bA bB) src)
    (hFitsSrc : SacContractBalance.Fits ((cond isA bA bB) src - amt)) (hFitsDst : SacContractBalance.Fits ((cond isA bA bB) dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) (cond isA wTokA wTokB) (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr (InvokerAuth.expire (pre ++ ⟨src, ⟨wTransferGrant (cond isA wTokA wTokB) src dst amt, [[]], parents⟩⟩ :: post))
        (cond isA (updateBal bA src dst amt) bA) (cond isA bB (updateBal bB src dst amt)) ∧
      (∀ s, s.contract ≠ cond isA wTokA wTokB → st'.store s = st.store s) := by
  cases isA
  · obtain ⟨st', hTr, hWfB', hAuth', hTtl', hNoS', hOther⟩ :=
      nestedSacTransfer_grant_any_ok (ctx := wCtx cid) src dst amt (wCtx_permissive cid wTokB) h.wfB
        (by rw [h.authEq]; exact hReentry) (by rw [h.authEq]; exact hFrames) hIndirect hTokNeSrc (by rw [h.authEq]; exact hTrackers)
        hSkip hParents hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨st', hTr, ⟨by rw [hAuth', h.authEq]; rfl, hTtl'.trans h.ttlEq,
      (h.wfA.withAuth st'.auth).of_other_contract_store hNoS' hTtl' hWfB'.noRef fun s hS => hOther s (by rw [hS]; decide), hWfB'⟩, hOther⟩
  · obtain ⟨st', hTr, hWfA', hAuth', hTtl', hNoS', hOther⟩ :=
      nestedSacTransfer_grant_any_ok (ctx := wCtx cid) src dst amt (wCtx_permissive cid wTokA) h.wfA
        (by rw [h.authEq]; exact hReentry) (by rw [h.authEq]; exact hFrames) hIndirect hTokNeSrc (by rw [h.authEq]; exact hTrackers)
        hSkip hParents hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨st', hTr, ⟨by rw [hAuth', h.authEq]; rfl, hTtl'.trans h.ttlEq, hWfA',
      (h.wfB.withAuth st'.auth).of_other_contract_store hNoS' hTtl' hWfA'.noRef fun s hS => hOther s (by rw [hS]; decide)⟩, hOther⟩

private theorem WitnessStInv.stepNestedTransferDirectA {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokA = none) (h2 : fr = inv :: rest) (h3 : inv.isContractCall = true) (h4 : inv.contract = src)
    (h5 : InvokerAuth.expire it = it) (h6 : src ∈ wAddrs.allParties) (h7 : dst ∈ wAddrs.allParties) (h8 : src ≠ dst)
    (h9 : 0 ≤ amt) (h10 : amt ≤ bA src) (h11 : SacContractBalance.Fits (bA src - amt)) (h12 : SacContractBalance.Fits (bA dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) wTokA (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr it (updateBal bA src dst amt) bB ∧ (∀ s, s.contract ≠ wTokA → st'.store s = st.store s) :=
  h.stepNestedTransferDirect true cid src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12

private theorem WitnessStInv.stepNestedTransferDirectB {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokB = none) (h2 : fr = inv :: rest) (h3 : inv.isContractCall = true) (h4 : inv.contract = src)
    (h5 : InvokerAuth.expire it = it) (h6 : src ∈ wAddrs.allParties) (h7 : dst ∈ wAddrs.allParties) (h8 : src ≠ dst)
    (h9 : 0 ≤ amt) (h10 : amt ≤ bB src) (h11 : SacContractBalance.Fits (bB src - amt)) (h12 : SacContractBalance.Fits (bB dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) wTokB (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr it bA (updateBal bB src dst amt) ∧ (∀ s, s.contract ≠ wTokB → st'.store s = st.store s) :=
  h.stepNestedTransferDirect false cid src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12

private theorem WitnessStInv.stepNestedTransferGrantA {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)} {pre post : InvokerAuth.TrackerSet}
    (h1 : LedgerState.reentryDistance fr wTokA = none) (h2 : fr = inv :: rest) (h3 : inv.contract ≠ src) (h4 : wTokA ≠ src)
    (h5 : it = pre ++ ⟨src, ⟨wTransferGrant wTokA src dst amt, [], parents⟩⟩ :: post)
    (h6 : ∀ t ∈ pre, t.grantor ≠ src) (h7 : Auth.nearestMatched parents = none)
    (h8 : src ∈ wAddrs.allParties) (h9 : dst ∈ wAddrs.allParties) (h10 : src ≠ dst)
    (h11 : 0 ≤ amt) (h12 : amt ≤ bA src) (h13 : SacContractBalance.Fits (bA src - amt)) (h14 : SacContractBalance.Fits (bA dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) wTokA (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr (InvokerAuth.expire (pre ++ ⟨src, ⟨wTransferGrant wTokA src dst amt, [[]], parents⟩⟩ :: post))
        (updateBal bA src dst amt) bB ∧ (∀ s, s.contract ≠ wTokA → st'.store s = st.store s) :=
  h.stepNestedTransferGrant true cid src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14

private theorem WitnessStInv.stepNestedTransferGrantB {st fr it bA bB} (h : WitnessStInv st fr it bA bB)
    (cid src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)} {pre post : InvokerAuth.TrackerSet}
    (h1 : LedgerState.reentryDistance fr wTokB = none) (h2 : fr = inv :: rest) (h3 : inv.contract ≠ src) (h4 : wTokB ≠ src)
    (h5 : it = pre ++ ⟨src, ⟨wTransferGrant wTokB src dst amt, [], parents⟩⟩ :: post)
    (h6 : ∀ t ∈ pre, t.grantor ≠ src) (h7 : Auth.nearestMatched parents = none)
    (h8 : src ∈ wAddrs.allParties) (h9 : dst ∈ wAddrs.allParties) (h10 : src ≠ dst)
    (h11 : 0 ≤ amt) (h12 : amt ≤ bB src) (h13 : SacContractBalance.Fits (bB src - amt)) (h14 : SacContractBalance.Fits (bB dst + amt)) :
    ∃ st', (nestedSacTransfer (wCtx cid) wTokB (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WitnessStInv st' fr (InvokerAuth.expire (pre ++ ⟨src, ⟨wTransferGrant wTokB src dst amt, [[]], parents⟩⟩ :: post))
        bA (updateBal bB src dst amt) ∧ (∀ s, s.contract ≠ wTokB → st'.store s = st.store s) :=
  h.stepNestedTransferGrant false cid src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14

private structure WitnessEnvInv (env : EnvState) (cid : Auth.ContractId)
    (frames : List (Auth.Invocation RuntimeVal)) (it : InvokerAuth.TrackerSet)
    (balsA balsB : Auth.ContractId → Int) : Prop where
  ctxEq : env.ctx = wCtx cid
  stInv : WitnessStInv env.state frames it balsA balsB

private theorem WitnessEnvInv.ofWEnv (cur inv : Auth.ContractId) (func : String) (grants : List (Auth.Tree RuntimeVal)) :
    WitnessEnvInv (wEnv cur inv func grants) cur
      [⟨cur, func, []⟩, ⟨inv, "caller", []⟩]
      (InvokerAuth.pushTrackers (grants.map (InvokerAuth.Tracker.start inv)) ⟨cur, func, []⟩)
      wInitBal wInitBal :=
  ⟨rfl, ⟨rfl, rfl, wStore_wellFormed wTokA (Or.inl rfl) _ rfl rfl rfl, wStore_wellFormed wTokB (Or.inr rfl) _ rfl rfl rfl⟩⟩

private theorem WitnessEnvInv.balA {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    {owner : Auth.ContractId} (hIn : owner ∈ wAddrs.allParties) : sacBalOf wTokA env.state.store owner = bA owner :=
  h.stInv.balA hIn

private theorem WitnessEnvInv.balB {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    {owner : Auth.ContractId} (hIn : owner ∈ wAddrs.allParties) : sacBalOf wTokB env.state.store owner = bB owner :=
  h.stInv.balB hIn

private theorem WitnessEnvInv.sumA {env cid fr it bA bB env0 cid0 fr0 it0 bA0 bB0}
    (h : WitnessEnvInv env cid fr it bA bB) (h0 : WitnessEnvInv env0 cid0 fr0 it0 bA0 bB0)
    {ps : List Auth.ContractId} (hSub : ∀ p ∈ ps, p ∈ wAddrs.allParties) (hEq : (ps.map bA).sum = (ps.map bA0).sum) :
    sumBalances wTokA env.state.store ps = sumBalances wTokA env0.state.store ps := by
  rw [sumBalances_of_wf h.stInv.wfA hSub, sumBalances_of_wf h0.stInv.wfA hSub, hEq]

private theorem WitnessEnvInv.sumB {env cid fr it bA bB env0 cid0 fr0 it0 bA0 bB0}
    (h : WitnessEnvInv env cid fr it bA bB) (h0 : WitnessEnvInv env0 cid0 fr0 it0 bA0 bB0)
    {ps : List Auth.ContractId} (hSub : ∀ p ∈ ps, p ∈ wAddrs.allParties) (hEq : (ps.map bB).sum = (ps.map bB0).sum) :
    sumBalances wTokB env.state.store ps = sumBalances wTokB env0.state.store ps := by
  rw [sumBalances_of_wf h.stInv.wfB hSub, sumBalances_of_wf h0.stInv.wfB hSub, hEq]

private theorem fiveParties_sub_all : ∀ p ∈ wAddrs.fiveParties, p ∈ wAddrs.allParties := fun p hp => by
  simp [ProtocolAddrs.fiveParties, ProtocolAddrs.allParties] at hp ⊢; tauto

private theorem allParties_sub_all : ∀ p ∈ wAddrs.allParties, p ∈ wAddrs.allParties := fun _ h => h

private theorem WitnessEnvInv.requireAuth {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (caller : Auth.ContractId) {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hFrames : fr = cur :: inv :: rest) (hCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    HostBridge.requireAuth env (.contract caller) = ok env :=
  requireAuth_direct_invoker env caller h.stInv.noSigned (by rw [h.stInv.authEq]; exact hFrames) hCall hWho

private theorem WitnessEnvInv.storageGet_none {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) {target : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError} {key : Key}
    (hNone : env.state.store ⟨target, .persistent, codec.encodeKey key⟩ = none) :
    storageGetOn env target codec key = ok none := by
  have hEnf : Storage.enforce (withContractEnv env target).ctx.storage ⟨target, .persistent, codec.encodeKey key⟩ .readOnly = .ok () := by
    rw [withContractEnv, h.ctxEq]; rfl
  unfold storageGetOn HostBridge.storageGet Storage.get Storage.has
  simp only [withContractEnv, withContractCtx, Storage.has_contract_data_spec, Storage.Context.slot] at hEnf ⊢
  simp [hEnf, Storage.valueAt, hNone, Except.map]

private theorem WitnessEnvInv.storageGet_some {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) {target : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError} {key : Key} {v : Value} {ttl : Option UInt32}
    (hSome : env.state.store ⟨target, .persistent, codec.encodeKey key⟩ = some ⟨codec.encodeValue v, ttl⟩)
    (hDec : codec.decodeValue (codec.encodeValue v) = .ok v) :
    storageGetOn env target codec key = ok (some v) := by
  have hEnf : Storage.enforce (withContractEnv env target).ctx.storage ⟨target, .persistent, codec.encodeKey key⟩ .readOnly = .ok () := by
    rw [withContractEnv, h.ctxEq]; rfl
  unfold storageGetOn HostBridge.storageGet Storage.get Storage.has Storage.getContractData
  simp only [withContractEnv, withContractCtx, Storage.has_contract_data_spec, Storage.Context.slot] at hEnf ⊢
  simp [hEnf, Storage.valueAt, hSome, hDec, Except.map, Except.mapError]

private theorem WitnessEnvInv.stepStorageSetOn {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (target : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key) (val : Value)
    (hNeA : wTokA ≠ target) (hNeB : wTokB ≠ target) (hNotExec : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ next, storageSetOn env target codec key val = ok next ∧ WitnessEnvInv next cid fr it bA bB ∧
      (∃ ttl, next.state.store ⟨target, .persistent, codec.encodeKey key⟩ = some ⟨codec.encodeValue val, ttl⟩) ∧
      (∀ slot, slot ≠ ⟨target, .persistent, codec.encodeKey key⟩ → next.state.store slot = env.state.store slot) := by
  let slot : Storage.Slot Auth.ContractId RuntimeVal := ⟨target, .persistent, codec.encodeKey key⟩
  let ttl := match env.state.store slot with | some p => p.liveUntilLedger | none => (withContractEnv env target).ctx.storage.ttlForNewEntry .persistent
  let next : EnvState := { env with state := { env.state with store := Storage.updateSlot env.state.store slot (some ⟨codec.encodeValue val, ttl⟩) } }
  have hBase := storageSet_ok (withContractEnv env target) .persistent codec key val (by rw [withContractEnv, h.ctxEq]; exact fun _ => rfl)
  have hSet : storageSetOn env target codec key val = ok next := by
    unfold storageSetOn
    change (do let mid ← HostBridge.storageSet (withContractEnv env target) .persistent codec key val; ok { env with state := mid.state }) = ok next
    rw [hBase.1]; simp only [bind_ok]; rfl
  have hOther : ∀ s, s ≠ slot → next.state.store s = env.state.store s := fun s hNe => by
    simp only [next, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun hEq => absurd hEq hNe
  exact ⟨next, hSet, ⟨h.ctxEq, ⟨h.stInv.authEq, h.stInv.ttlEq,
    wf_of_other_slot h.stInv.wfA h.stInv.noSigned rfl hNeA hNotExec hOther,
    wf_of_other_slot h.stInv.wfB h.stInv.noSigned rfl hNeB hNotExec hOther⟩⟩, ⟨ttl, by simp [next, slot]⟩, hOther⟩

private theorem WitnessEnvInv.stepStorageRemoveOn {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (target : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key)
    (hNeA : wTokA ≠ target) (hNeB : wTokB ≠ target) :
    ∃ next, storageRemoveOn env target codec key = ok next ∧ WitnessEnvInv next cid fr it bA bB ∧
      next.state.store ⟨target, .persistent, codec.encodeKey key⟩ = none ∧
      (∀ slot, slot ≠ ⟨target, .persistent, codec.encodeKey key⟩ → next.state.store slot = env.state.store slot) := by
  let slot : Storage.Slot Auth.ContractId RuntimeVal := ⟨target, .persistent, codec.encodeKey key⟩
  let next : EnvState := { env with state := { env.state with store := Storage.updateSlot env.state.store slot none } }
  have hEnf : Storage.enforce (withContractEnv env target).ctx.storage slot .readWrite = .ok () := by rw [withContractEnv, h.ctxEq]; rfl
  have hRem : storageRemoveOn env target codec key = ok next := by
    unfold storageRemoveOn HostBridge.storageRemove Storage.remove
    simp only [Storage.delContractData, Storage.Context.slot, withContractEnv, withContractCtx] at hEnf ⊢
    simp [liftStorageError, HostBridge.liftHost, hEnf, Except.map, Except.mapError, next, slot]
  have hOther : ∀ s, s ≠ slot → next.state.store s = env.state.store s := fun s hNe => by
    simp only [next, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun hEq => absurd hEq hNe
  have hNoRef : ∀ c ref, next.state.store ⟨c, .persistent, .executableTag ref⟩ = none := fun c ref => by
    dsimp only [next, Storage.updateSlot]; split <;> [rfl; exact h.stInv.wfA.noRef c ref]
  exact ⟨next, hRem, ⟨h.ctxEq, ⟨h.stInv.authEq, h.stInv.ttlEq,
    h.stInv.wfA.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => hNeA (by rw [← hS, hE])),
    h.stInv.wfB.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => hNeB (by rw [← hS, hE]))⟩⟩,
    by simp [next, slot, Storage.updateSlot], hOther⟩

private theorem WitnessEnvInv.stepEmitEventOn {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (target : Auth.ContractId) (topics : List RuntimeVal) (evData : RuntimeVal) :
    ∃ next, emitEventOn env target topics evData = ok next ∧ WitnessEnvInv next cid fr it bA bB ∧ next.state.store = env.state.store := by
  let next : EnvState := { env with state := { env.state with events := Events.publish env.state.events target topics evData } }
  exact ⟨next, by unfold emitEventOn HostBridge.emitEvent withContractEnv withContractCtx; simp [next]; rfl,
    ⟨h.ctxEq, ⟨h.stInv.authEq, h.stInv.ttlEq, h.stInv.wfA.withEvents _, h.stInv.wfB.withEvents _⟩⟩, rfl⟩

private theorem WitnessEnvInv.stepAddGrant {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (tok grantor dst : Auth.ContractId) (amt : Int) {fn : String} {args : List RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hFrames : fr = ⟨grantor, fn, args⟩ :: rest) :
    ∃ next, addInvokerTransferGrant env tok (.contract grantor) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr (it ++ [InvokerAuth.Tracker.start grantor (wTransferGrant tok grantor dst amt)]) bA bB ∧
      next.state.store = env.state.store := by
  let it' := it ++ [InvokerAuth.Tracker.start grantor (wTransferGrant tok grantor dst amt)]
  let next : EnvState := { env with state := { env.state with auth := wMkAuth fr it' } }
  have hG : addInvokerTransferGrant env tok (.contract grantor) (.contract dst) amt = ok next := by
    unfold addInvokerTransferGrant; dsimp only; rw [h.stInv.authEq]
    rw [SourceAccountAuth.addInvokerGrants_appends (wMkAuth fr it) _ _ _ hFrames]; rfl
  exact ⟨next, hG, ⟨h.ctxEq, ⟨rfl, h.stInv.ttlEq, h.stInv.wfA.withAuth _, h.stInv.wfB.withAuth _⟩⟩, rfl⟩

private theorem WitnessEnvInv.stepSacTransferDirect {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (isA : Bool) (src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hReentry : LedgerState.reentryDistance fr (cond isA wTokA wTokB) = none)
    (hFrames : fr = inv :: rest) (hInvCall : inv.isContractCall = true) (hInvSrc : inv.contract = src)
    (hExp : InvokerAuth.expire it = it) (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ (cond isA bA bB) src)
    (hFitsSrc : SacContractBalance.Fits ((cond isA bA bB) src - amt)) (hFitsDst : SacContractBalance.Fits ((cond isA bA bB) dst + amt)) :
    ∃ next, sacTransferOn env (cond isA wTokA wTokB) (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr it (cond isA (updateBal bA src dst amt) bA) (cond isA bB (updateBal bB src dst amt)) ∧
      (∀ s, s.contract ≠ cond isA wTokA wTokB → next.state.store s = env.state.store s) := by
  cases isA
  · obtain ⟨next, hTr, hCtx, hWfB', hAuth', hTtl', hNoS', hOther⟩ :=
      sacTransferOn_direct_ok src dst amt (by rw [h.ctxEq]; exact wCtx_permissive cid wTokB) h.stInv.wfB
        (by rw [h.stInv.authEq]; exact hReentry) (by rw [h.stInv.authEq]; exact hFrames) hInvCall hInvSrc
        (by rw [h.stInv.authEq]; exact hExp) hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨next, hTr, ⟨hCtx.trans h.ctxEq, ⟨hAuth'.trans h.stInv.authEq, hTtl'.trans h.stInv.ttlEq,
      (h.stInv.wfA.withAuth next.state.auth).of_other_contract_store hNoS' hTtl' hWfB'.noRef fun s hS => hOther s (by rw [hS]; decide), hWfB'⟩⟩, hOther⟩
  · obtain ⟨next, hTr, hCtx, hWfA', hAuth', hTtl', hNoS', hOther⟩ :=
      sacTransferOn_direct_ok src dst amt (by rw [h.ctxEq]; exact wCtx_permissive cid wTokA) h.stInv.wfA
        (by rw [h.stInv.authEq]; exact hReentry) (by rw [h.stInv.authEq]; exact hFrames) hInvCall hInvSrc
        (by rw [h.stInv.authEq]; exact hExp) hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨next, hTr, ⟨hCtx.trans h.ctxEq, ⟨hAuth'.trans h.stInv.authEq, hTtl'.trans h.stInv.ttlEq, hWfA',
      (h.stInv.wfB.withAuth next.state.auth).of_other_contract_store hNoS' hTtl' hWfA'.noRef fun s hS => hOther s (by rw [hS]; decide)⟩⟩, hOther⟩

private theorem WitnessEnvInv.stepSacTransferGrant {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (isA : Bool) (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)} {parents : List (Auth.Frame RuntimeVal)}
    (hReentry : LedgerState.reentryDistance fr (cond isA wTokA wTokB) = none)
    (hFrames : fr = inv :: rest) (hIndirect : inv.contract ≠ src) (hTokNeSrc : cond isA wTokA wTokB ≠ src)
    (hTrackers : it = [⟨src, { root := wTransferGrant (cond isA wTokA wTokB) src dst amt, consumed := [], frames := parents }⟩])
    (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ wAddrs.allParties) (hDst : dst ∈ wAddrs.allParties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ (cond isA bA bB) src)
    (hFitsSrc : SacContractBalance.Fits ((cond isA bA bB) src - amt)) (hFitsDst : SacContractBalance.Fits ((cond isA bA bB) dst + amt)) :
    ∃ next, sacTransferOn env (cond isA wTokA wTokB) (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr (InvokerAuth.expire [⟨src, { root := wTransferGrant (cond isA wTokA wTokB) src dst amt, consumed := [[]], frames := parents }⟩])
        (cond isA (updateBal bA src dst amt) bA) (cond isA bB (updateBal bB src dst amt)) ∧
      (∀ s, s.contract ≠ cond isA wTokA wTokB → next.state.store s = env.state.store s) := by
  cases isA
  · obtain ⟨next, hTr, hCtx, hWfB', hAuth', hTtl', hNoS', hOther⟩ :=
      sacTransferOn_grant_ok src dst amt (by rw [h.ctxEq]; exact wCtx_permissive cid wTokB) h.stInv.wfB
        (by rw [h.stInv.authEq]; exact hReentry) (by rw [h.stInv.authEq]; exact hFrames) hIndirect hTokNeSrc
        (wTransferGrant wTokB src dst amt) rfl (by rw [h.stInv.authEq]; exact hTrackers) hParents
        hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨next, hTr, ⟨hCtx.trans h.ctxEq, ⟨by rw [hAuth', h.stInv.authEq]; rfl, hTtl'.trans h.stInv.ttlEq,
      (h.stInv.wfA.withAuth next.state.auth).of_other_contract_store hNoS' hTtl' hWfB'.noRef fun s hS => hOther s (by rw [hS]; decide), hWfB'⟩⟩, hOther⟩
  · obtain ⟨next, hTr, hCtx, hWfA', hAuth', hTtl', hNoS', hOther⟩ :=
      sacTransferOn_grant_ok src dst amt (by rw [h.ctxEq]; exact wCtx_permissive cid wTokA) h.stInv.wfA
        (by rw [h.stInv.authEq]; exact hReentry) (by rw [h.stInv.authEq]; exact hFrames) hIndirect hTokNeSrc
        (wTransferGrant wTokA src dst amt) rfl (by rw [h.stInv.authEq]; exact hTrackers) hParents
        hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst
    exact ⟨next, hTr, ⟨hCtx.trans h.ctxEq, ⟨by rw [hAuth', h.stInv.authEq]; rfl, hTtl'.trans h.stInv.ttlEq, hWfA',
      (h.stInv.wfB.withAuth next.state.auth).of_other_contract_store hNoS' hTtl' hWfA'.noRef fun s hS => hOther s (by rw [hS]; decide)⟩⟩, hOther⟩

private theorem WitnessEnvInv.stepInvokeWriteEmit {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key) (val : Value) (topic : String) (evData : RuntimeVal)
    (hNeA : wTokA ≠ calleeId) (hNeB : wTokB ≠ calleeId) (hReentry : LedgerState.reentryDistance fr calleeId = none)
    (hExp : InvokerAuth.expire it = it) (hNotExec : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ next, invokeWriteEmit env calleeId func args codec key val topic evData = ok next ∧
      WitnessEnvInv next cid fr it bA bB ∧ (∀ slot, slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) := by
  obtain ⟨next, hOk, hCtx, hAuth, hTtl, hNoS, hNoRef, hOther⟩ :=
    invokeWriteEmit_ok env calleeId func args codec key val topic evData
      (by rw [h.ctxEq]; exact fun _ => rfl) h.stInv.noSigned (by rw [h.stInv.authEq]; exact hReentry)
      (by rw [h.stInv.authEq]; exact hExp) hNotExec
  exact ⟨next, hOk, ⟨hCtx.trans h.ctxEq, ⟨hAuth.trans h.stInv.authEq, hTtl.trans h.stInv.ttlEq,
    h.stInv.wfA.of_other_contract_store hNoS hTtl (fun c r => hNoRef c r (h.stInv.wfA.noRef c r)) (fun s hS => hOther s (hS ▸ hNeA)),
    h.stInv.wfB.of_other_contract_store hNoS hTtl (fun c r => hNoRef c r (h.stInv.wfB.noRef c r)) (fun s hS => hOther s (hS ▸ hNeB))⟩⟩, hOther⟩

private theorem WitnessEnvInv.stepInvokeTransferWriteEmit {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (isA : Bool) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (dst : Auth.ContractId) (amt : Int) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (val : Value) (topic : String) (evData : RuntimeVal)
    (hNeA : wTokA ≠ calleeId) (hNeB : wTokB ≠ calleeId) (hReCallee : LedgerState.reentryDistance fr calleeId = none)
    (hReTok : LedgerState.reentryDistance (⟨calleeId, func, args⟩ :: fr) (cond isA wTokA wTokB) = none)
    (hFuncCall : (Auth.Invocation.mk calleeId func args).isContractCall = true)
    (hExp : InvokerAuth.expire it = it)
    (hExpPush : InvokerAuth.expire (InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩) = InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩)
    (hCalleeIn : calleeId ∈ wAddrs.allParties) (hDstIn : dst ∈ wAddrs.allParties) (hNe : calleeId ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ (cond isA bA bB) calleeId)
    (hFitsSrc : SacContractBalance.Fits ((cond isA bA bB) calleeId - amt)) (hFitsDst : SacContractBalance.Fits ((cond isA bA bB) dst + amt))
    (hNotExec : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ next, invokeTransferWriteEmit env calleeId func args (cond isA wTokA wTokB) (.contract calleeId) (.contract dst) amt
        codec key val topic evData = ok next ∧
      WitnessEnvInv next cid fr it (cond isA (updateBal bA calleeId dst amt) bA) (cond isA bB (updateBal bB calleeId dst amt)) ∧
      (∀ slot, slot.contract ≠ cond isA wTokA wTokB → slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) := by
  cases isA
  · obtain ⟨next, hOk, hCtx, hWfB', hAuth', hTtl', hNoS', hOther⟩ :=
      invokeTransferWriteEmit_direct_ok env calleeId func args dst amt codec key val topic evData
        (by rw [h.ctxEq]; exact wCtx_permissive cid wTokB) h.stInv.wfB
        (by rw [h.stInv.authEq]; exact hReCallee) (by rw [h.stInv.authEq]; exact hReTok) hNeB hFuncCall
        (by rw [h.stInv.authEq]; exact hExp) (by rw [h.stInv.authEq]; exact hExpPush)
        hCalleeIn hDstIn hNe hNonneg hLe hFitsSrc hFitsDst hNotExec
    exact ⟨next, hOk, ⟨hCtx.trans h.ctxEq, ⟨hAuth'.trans h.stInv.authEq, hTtl'.trans h.stInv.ttlEq,
      h.stInv.wfA.of_other_contract_store hNoS' hTtl' hWfB'.noRef fun s hS => hOther s (by rw [hS]; decide) (hS ▸ hNeA), hWfB'⟩⟩, hOther⟩
  · obtain ⟨next, hOk, hCtx, hWfA', hAuth', hTtl', hNoS', hOther⟩ :=
      invokeTransferWriteEmit_direct_ok env calleeId func args dst amt codec key val topic evData
        (by rw [h.ctxEq]; exact wCtx_permissive cid wTokA) h.stInv.wfA
        (by rw [h.stInv.authEq]; exact hReCallee) (by rw [h.stInv.authEq]; exact hReTok) hNeA hFuncCall
        (by rw [h.stInv.authEq]; exact hExp) (by rw [h.stInv.authEq]; exact hExpPush)
        hCalleeIn hDstIn hNe hNonneg hLe hFitsSrc hFitsDst hNotExec
    exact ⟨next, hOk, ⟨hCtx.trans h.ctxEq, ⟨hAuth'.trans h.stInv.authEq, hTtl'.trans h.stInv.ttlEq, hWfA',
      h.stInv.wfB.of_other_contract_store hNoS' hTtl' hWfA'.noRef fun s hS => hOther s (by rw [hS]; decide) (hS ▸ hNeB)⟩⟩, hOther⟩

private theorem WitnessEnvInv.stepSacTransferDirectA {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokA = none) (h2 : fr = inv :: rest) (h3 : inv.isContractCall = true) (h4 : inv.contract = src)
    (h5 : InvokerAuth.expire it = it) (h6 : src ∈ wAddrs.allParties) (h7 : dst ∈ wAddrs.allParties) (h8 : src ≠ dst)
    (h9 : 0 ≤ amt) (h10 : amt ≤ bA src) (h11 : SacContractBalance.Fits (bA src - amt)) (h12 : SacContractBalance.Fits (bA dst + amt)) :
    ∃ next, sacTransferOn env wTokA (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr it (updateBal bA src dst amt) bB ∧ (∀ s, s.contract ≠ wTokA → next.state.store s = env.state.store s) :=
  h.stepSacTransferDirect true src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12

private theorem WitnessEnvInv.stepSacTransferDirectB {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokB = none) (h2 : fr = inv :: rest) (h3 : inv.isContractCall = true) (h4 : inv.contract = src)
    (h5 : InvokerAuth.expire it = it) (h6 : src ∈ wAddrs.allParties) (h7 : dst ∈ wAddrs.allParties) (h8 : src ≠ dst)
    (h9 : 0 ≤ amt) (h10 : amt ≤ bB src) (h11 : SacContractBalance.Fits (bB src - amt)) (h12 : SacContractBalance.Fits (bB dst + amt)) :
    ∃ next, sacTransferOn env wTokB (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr it bA (updateBal bB src dst amt) ∧ (∀ s, s.contract ≠ wTokB → next.state.store s = env.state.store s) :=
  h.stepSacTransferDirect false src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12

private theorem WitnessEnvInv.stepSacTransferGrantA {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)} {parents : List (Auth.Frame RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokA = none) (h2 : fr = inv :: rest) (h3 : inv.contract ≠ src) (h4 : wTokA ≠ src)
    (h5 : it = [⟨src, { root := wTransferGrant wTokA src dst amt, consumed := [], frames := parents }⟩]) (h6 : Auth.nearestMatched parents = none)
    (h7 : src ∈ wAddrs.allParties) (h8 : dst ∈ wAddrs.allParties) (h9 : src ≠ dst)
    (h10 : 0 ≤ amt) (h11 : amt ≤ bA src) (h12 : SacContractBalance.Fits (bA src - amt)) (h13 : SacContractBalance.Fits (bA dst + amt)) :
    ∃ next, sacTransferOn env wTokA (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr (InvokerAuth.expire [⟨src, { root := wTransferGrant wTokA src dst amt, consumed := [[]], frames := parents }⟩])
        (updateBal bA src dst amt) bB ∧ (∀ s, s.contract ≠ wTokA → next.state.store s = env.state.store s) :=
  h.stepSacTransferGrant true src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13

private theorem WitnessEnvInv.stepSacTransferGrantB {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (src dst : Auth.ContractId) (amt : Int) {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)} {parents : List (Auth.Frame RuntimeVal)}
    (h1 : LedgerState.reentryDistance fr wTokB = none) (h2 : fr = inv :: rest) (h3 : inv.contract ≠ src) (h4 : wTokB ≠ src)
    (h5 : it = [⟨src, { root := wTransferGrant wTokB src dst amt, consumed := [], frames := parents }⟩]) (h6 : Auth.nearestMatched parents = none)
    (h7 : src ∈ wAddrs.allParties) (h8 : dst ∈ wAddrs.allParties) (h9 : src ≠ dst)
    (h10 : 0 ≤ amt) (h11 : amt ≤ bB src) (h12 : SacContractBalance.Fits (bB src - amt)) (h13 : SacContractBalance.Fits (bB dst + amt)) :
    ∃ next, sacTransferOn env wTokB (.contract src) (.contract dst) amt = ok next ∧
      WitnessEnvInv next cid fr (InvokerAuth.expire [⟨src, { root := wTransferGrant wTokB src dst amt, consumed := [[]], frames := parents }⟩])
        bA (updateBal bB src dst amt) ∧ (∀ s, s.contract ≠ wTokB → next.state.store s = env.state.store s) :=
  h.stepSacTransferGrant false src dst amt h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13

private theorem WitnessEnvInv.stepInvokeTransferWriteEmitA {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (dst : Auth.ContractId) (amt : Int) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (val : Value) (topic : String) (evData : RuntimeVal)
    (h1 : wTokA ≠ calleeId) (h2 : wTokB ≠ calleeId) (h3 : LedgerState.reentryDistance fr calleeId = none)
    (h4 : LedgerState.reentryDistance (⟨calleeId, func, args⟩ :: fr) wTokA = none) (h5 : (Auth.Invocation.mk calleeId func args).isContractCall = true)
    (h6 : InvokerAuth.expire it = it) (h7 : InvokerAuth.expire (InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩) = InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩)
    (h8 : calleeId ∈ wAddrs.allParties) (h9 : dst ∈ wAddrs.allParties) (h10 : calleeId ≠ dst)
    (h11 : 0 ≤ amt) (h12 : amt ≤ bA calleeId) (h13 : SacContractBalance.Fits (bA calleeId - amt)) (h14 : SacContractBalance.Fits (bA dst + amt))
    (h15 : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ next, invokeTransferWriteEmit env calleeId func args wTokA (.contract calleeId) (.contract dst) amt codec key val topic evData = ok next ∧
      WitnessEnvInv next cid fr it (updateBal bA calleeId dst amt) bB ∧
      (∀ slot, slot.contract ≠ wTokA → slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) :=
  h.stepInvokeTransferWriteEmit true calleeId func args dst amt codec key val topic evData h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15

private theorem WitnessEnvInv.stepInvokeTransferWriteEmitB {Key Value DecodeError : Type} {env cid fr it bA bB}
    (h : WitnessEnvInv env cid fr it bA bB) (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal)
    (dst : Auth.ContractId) (amt : Int) (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (val : Value) (topic : String) (evData : RuntimeVal)
    (h1 : wTokA ≠ calleeId) (h2 : wTokB ≠ calleeId) (h3 : LedgerState.reentryDistance fr calleeId = none)
    (h4 : LedgerState.reentryDistance (⟨calleeId, func, args⟩ :: fr) wTokB = none) (h5 : (Auth.Invocation.mk calleeId func args).isContractCall = true)
    (h6 : InvokerAuth.expire it = it) (h7 : InvokerAuth.expire (InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩) = InvokerAuth.pushTrackers it ⟨calleeId, func, args⟩)
    (h8 : calleeId ∈ wAddrs.allParties) (h9 : dst ∈ wAddrs.allParties) (h10 : calleeId ≠ dst)
    (h11 : 0 ≤ amt) (h12 : amt ≤ bB calleeId) (h13 : SacContractBalance.Fits (bB calleeId - amt)) (h14 : SacContractBalance.Fits (bB dst + amt))
    (h15 : ∀ ref, codec.encodeKey key ≠ .executableTag ref) :
    ∃ next, invokeTransferWriteEmit env calleeId func args wTokB (.contract calleeId) (.contract dst) amt codec key val topic evData = ok next ∧
      WitnessEnvInv next cid fr it bA (updateBal bB calleeId dst amt) ∧
      (∀ slot, slot.contract ≠ wTokB → slot.contract ≠ calleeId → next.state.store slot = env.state.store slot) :=
  h.stepInvokeTransferWriteEmit false calleeId func args dst amt codec key val topic evData h1 h2 h3 h4 h5 h6 h7 h8 h9 h10 h11 h12 h13 h14 h15

private theorem WitnessEnvInv.stepInvokeContract {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (calleeId : Auth.ContractId) (func : String) (args : List RuntimeVal) (res : RuntimeVal)
    (body : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
    {childSt : LedgerState.State} {cFr : List (Auth.Invocation RuntimeVal)} {cIt : InvokerAuth.TrackerSet} {bA' bB' : Auth.ContractId → Int}
    (hReentry : LedgerState.reentryDistance fr calleeId = none)
    (hRun : body.run (LedgerState.pushAuthFrame ⟨calleeId, func, args⟩ env.state) = (.ok res, childSt))
    (hChildInv : WitnessStInv childSt cFr cIt bA' bB') :
    ∃ next, HostBridge.invokeContract env calleeId func args body = ok (res, next) ∧
      WitnessEnvInv next cid (cFr.drop 1) (InvokerAuth.popTrackers cIt) bA' bB' ∧ next.state.store = childSt.store := by
  have hCall := ledgerCall_ok (by simpa [LedgerState.State.activeFrames, h.stInv.noSigned, h.stInv.authEq, wMkAuth] using hReentry) hRun
  exact ⟨{ env with state := LedgerState.popAuthFrame childSt },
    by unfold HostBridge.invokeContract HostBridge.liftHost; rw [hCall]; rfl, ⟨h.ctxEq, hChildInv.popFrame⟩, rfl⟩

private theorem WitnessEnvInv.flagGet_none {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    (hNone : env.state.store (flashFlagSlot wCtrl) = none) : flagGet env wCtrl = ok none := by
  have hEnf : Storage.enforce (withContractEnv env wCtrl).ctx.storage (flashFlagSlot wCtrl) .readOnly = .ok () := by
    rw [withContractEnv, h.ctxEq]; rfl
  unfold flagGet HostBridge.storageGet Storage.get Storage.has
  simp only [withContractEnv, withContractCtx, Storage.has_contract_data_spec, Storage.Context.slot] at hEnf ⊢
  simp [hEnf, Storage.valueAt, hNone, Except.map]

private theorem WitnessEnvInv.stepFlagSet {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB) :
    ∃ next, flagSet env wCtrl = ok next ∧ WitnessEnvInv next cid fr it bA bB ∧
      (∀ slot, slot ≠ flashFlagSlot wCtrl → next.state.store slot = env.state.store slot) := by
  let slot : Storage.Slot Auth.ContractId RuntimeVal := flashFlagSlot wCtrl
  let ttl := match env.state.store slot with | some p => p.liveUntilLedger | none => (withContractEnv env wCtrl).ctx.storage.ttlForNewEntry .temporary
  let next : EnvState := { env with state := { env.state with store := Storage.updateSlot env.state.store slot (some ⟨flashGuardCodec.encodeValue true, ttl⟩) } }
  have hBase := storageSet_ok (withContractEnv env wCtrl) .temporary flashGuardCodec () true (by rw [withContractEnv, h.ctxEq]; exact fun _ => rfl)
  have hSet : flagSet env wCtrl = ok next := by
    unfold flagSet
    change (do let mid ← HostBridge.storageSet (withContractEnv env wCtrl) .temporary flashGuardCodec () true; ok { env with state := mid.state }) = ok next
    rw [hBase.1]; simp only [bind_ok]; rfl
  have hOther : ∀ s, s ≠ slot → next.state.store s = env.state.store s := fun s hNe => by
    simp only [next, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun hEq => absurd hEq hNe
  have hNoRef : ∀ c ref, next.state.store ⟨c, .persistent, .executableTag ref⟩ = none := fun c ref => by
    rw [hOther _ (by simp [slot, flashFlagSlot])]; exact h.stInv.wfA.noRef c ref
  exact ⟨next, hSet, ⟨h.ctxEq, ⟨h.stInv.authEq, h.stInv.ttlEq,
    h.stInv.wfA.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => (by decide : wTokA ≠ wCtrl) (by rw [← hS, hE])),
    h.stInv.wfB.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => (by decide : wTokB ≠ wCtrl) (by rw [← hS, hE]))⟩⟩,
    hOther⟩

private theorem WitnessEnvInv.stepFlagRemove {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB) :
    ∃ next, flagRemove env wCtrl = ok next ∧ WitnessEnvInv next cid fr it bA bB ∧
      next.state.store (flashFlagSlot wCtrl) = none ∧
      (∀ slot, slot ≠ flashFlagSlot wCtrl → next.state.store slot = env.state.store slot) := by
  let slot : Storage.Slot Auth.ContractId RuntimeVal := flashFlagSlot wCtrl
  let next : EnvState := { env with state := { env.state with store := Storage.updateSlot env.state.store slot none } }
  have hEnf : Storage.enforce (withContractEnv env wCtrl).ctx.storage slot .readWrite = .ok () := by rw [withContractEnv, h.ctxEq]; rfl
  have hRem : flagRemove env wCtrl = ok next := by
    unfold flagRemove HostBridge.storageRemove Storage.remove
    simp only [Storage.delContractData, Storage.Context.slot, withContractEnv, withContractCtx] at hEnf ⊢
    simp [liftStorageError, HostBridge.liftHost, hEnf, Except.map, Except.mapError, next, slot]
  have hOther : ∀ s, s ≠ slot → next.state.store s = env.state.store s := fun s hNe => by
    simp only [next, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun hEq => absurd hEq hNe
  have hNoRef : ∀ c ref, next.state.store ⟨c, .persistent, .executableTag ref⟩ = none := fun c ref => by
    rw [hOther _ (by simp [slot, flashFlagSlot])]; exact h.stInv.wfA.noRef c ref
  exact ⟨next, hRem, ⟨h.ctxEq, ⟨h.stInv.authEq, h.stInv.ttlEq,
    h.stInv.wfA.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => (by decide : wTokA ≠ wCtrl) (by rw [← hS, hE])),
    h.stInv.wfB.of_other_contract_store h.stInv.noSigned rfl hNoRef (fun s hS => hOther s fun hE => (by decide : wTokB ≠ wCtrl) (by rw [← hS, hE]))⟩⟩,
    by simp [next, slot, Storage.updateSlot], hOther⟩

private theorem WitnessEnvInv.stepWithFlashGuard {α : Type} {env cid fr it bA bB} (h : WitnessEnvInv env cid fr it bA bB)
    {action : EnvState → Result (α × EnvState)} {res : α}
    {fr' : List (Auth.Invocation RuntimeVal)} {it' : InvokerAuth.TrackerSet} {bA' bB' : Auth.ContractId → Int}
    (hFgNone : env.state.store (flashFlagSlot wCtrl) = none)
    (hAct : ∀ eG, WitnessEnvInv eG cid fr it bA bB → ∃ eA, action eG = ok (res, eA) ∧ WitnessEnvInv eA cid fr' it' bA' bB') :
    ∃ next, withFlashGuard wAddrs env action = ok (res, next) ∧ WitnessEnvInv next cid fr' it' bA' bB' ∧
      next.state.store (flashFlagSlot wCtrl) = none := by
  have hGet := h.flagGet_none hFgNone
  obtain ⟨e1, hSet, hInv1, _⟩ := h.stepFlagSet
  obtain ⟨e2, hRun, hInv2⟩ := hAct e1 hInv1
  obtain ⟨e3, hRem, hInv3, hClr, _⟩ := hInv2.stepFlagRemove
  exact ⟨e3, withFlashGuard_ok hGet hSet hRun hRem, hInv3, hClr⟩

theorem controller_pool_supply_nonvacuous :
    let env := wEnv wCtrl wUser "supply" [wTransferGrant wTokB wUser wPool 1000]
    let req : SupplyRequest := { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000, market := wMarket, account := wAccount }
    ∃ mOut aOut next,
      controllerSupplyFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧ mOut.cash = 51000 ∧ aOut.collateral = 1000 ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties = sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokB next.state.store wPool = 51000 ∧ sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have h0 : WitnessEnvInv env _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "supply" [wTransferGrant wTokB wUser wPool 1000]
  obtain ⟨e2, h2, hI2, _⟩ := h0.stepSacTransferGrantB wUser wPool 1000 rfl rfl (by decide) (by decide) rfl rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let mOut : PoolMarketState := { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
  obtain ⟨e3, h3, hI3, _⟩ := hI2.stepInvokeWriteEmit wPool "supply" [StellarAsset.intValue 1000]
    poolMarketCodec ⟨1, wTokB⟩ mOut "pool_supply" (StellarAsset.intValue 1000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  let aOut : AccountPositionState := { wAccount with collateral := wAccount.collateral + 1000 }
  obtain ⟨e4, h4, hI4, _, _⟩ := hI3.stepStorageSetOn wCtrl controllerAccountCodec 1 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e5, h5, hI5, _⟩ := hI4.stepEmitEventOn wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000)
  have hFlow : controllerSupplyFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), e5) := by
    unfold controllerSupplyFlow
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wEnv, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok]
    simp only [req, wAddrs, show decide ((0 : Int) < 1000) = true by decide, requireCond_true, bind_ok]
    rw [h2, bind_ok, h3, bind_ok, h4, bind_ok, h5, bind_ok]
  exact ⟨mOut, aOut, e5, hFlow, rfl, rfl, hI5.sumB h0 fiveParties_sub_all (by decide),
    by rw [hI5.balB (by w_party)]; decide, by rw [hI5.balB (by w_party)]; decide⟩

theorem strategy_multiply_with_swap_nonvacuous :
    let env := wEnv wCtrl wUser "multiply" [wTransferGrant wTokB wUser wCtrl 1000]
    let req : MultiplyRequest :=
      { accountId := 1, hubId := 1, debtTokenId := wTokA, colTokenId := wTokB,
        initialCol := 1000, debtAmount := 2000, strategyFee := 0, minColOut := 1900,
        swappedColOut := 2000, swapFeeBps := 50, prevSwapFeeAccrued := 0,
        debtMarket := wMarket, colMarket := wMarket, account := wAccount }
    ∃ aOut swapFee totalCol next,
      multiplyFlow wAddrs (.contract wUser) env req = ok ((aOut, swapFee, totalCol), next) ∧
      aOut.isHealthyLtv = true ∧ swapFee = 10 ∧ totalCol = 3000 ∧
      sumBalances wTokA next.state.store wAddrs.fiveParties = sumBalances wTokA env.state.store wAddrs.fiveParties ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties = sumBalances wTokB env.state.store wAddrs.fiveParties ∧
      sacBalOf wTokA next.state.store wCtrl = 0 ∧ sacBalOf wTokB next.state.store wCtrl = 0 := by
  intro env req
  have h0 : WitnessEnvInv env _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "multiply" [wTransferGrant wTokB wUser wCtrl 1000]
  obtain ⟨e2, h2, hI2, _⟩ := h0.stepSacTransferGrantB wUser wCtrl 1000 rfl rfl (by decide) (by decide) rfl rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let nextDebtMarket : PoolMarketState :=
    { wMarket with cash := wMarket.cash - (2000 - 0), totalBorrowed := wMarket.totalBorrowed + 2000, revenue := wMarket.revenue + 0 }
  obtain ⟨e3, h3, hI3, _⟩ := hI2.stepInvokeTransferWriteEmitA wPool "create_strategy" [StellarAsset.intValue 2000]
    wCtrl (2000 - 0) poolMarketCodec ⟨1, wTokA⟩ nextDebtMarket "pool_strategy_borrow" (StellarAsset.intValue (2000 - 0))
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  obtain ⟨e4, h4, hI4, _⟩ := hI3.stepAddGrant wTokA wCtrl wSwap (2000 - 0) rfl
  let swapReq : SwapRequest :=
    { trader := wAddrs.controllerId, recipient := wAddrs.controllerId, tokenIn := wTokA, tokenOut := wTokB,
      amountIn := 2000, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0 }
  let swapInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_strategy", [StellarAsset.intValue 2000, StellarAsset.intValue 1900]⟩
  have hS0 := hI4.stInv.pushFrame swapInv
  obtain ⟨sw1, hSw1, hIS1, _⟩ := hS0.stepNestedTransferGrantA wCtrl wCtrl wSwap 2000
    (pre := [⟨wUser, { root := wTransferGrant wTokB wUser wCtrl 1000, consumed := [[]], frames := [⟨swapInv, none⟩, ⟨⟨wCtrl, "multiply", []⟩, none⟩] }⟩])
    (post := []) (parents := [⟨swapInv, none⟩]) rfl rfl (by decide) (by decide) rfl (fun t ht => by simp at ht; subst ht; decide) rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨sw2, hSw2, hIS2, _⟩ := hIS1.stepNestedTransferDirectA wCtrl wSwap wFeeR 10
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨sw3, hSw3, hIS3, _, _⟩ := hIS2.stepNestedStorageSet wCtrl wSwap swapFeeCodec wTokA (0 + 10)
    (by decide) (by decide) (fun _ => by simp [swapFeeCodec])
  obtain ⟨sw4, hSw4, hIS4, _⟩ := hIS3.stepNestedTransferDirectB wCtrl wSwap wCtrl 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let sw5 : LedgerState.State := { sw4 with events := Events.record sw4.events wSwap [.symbol "swap".toUTF8] (StellarAsset.intValue 2000) }
  have hIS5 : WitnessStInv sw5 _ _ _ _ := ⟨hIS4.authEq, hIS4.ttlEq, hIS4.wfA.withEvents _, hIS4.wfB.withEvents _⟩
  have hFeeVal : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
  obtain ⟨e5, hSwInv, hI5, _⟩ := hI4.stepInvokeContract wSwap "execute_strategy"
    [StellarAsset.intValue 2000, StellarAsset.intValue 1900] (StellarAsset.intValue 2000)
    (mockSwapAggregatorBody wAddrs e4.ctx swapReq) rfl
    (by
      rw [hI4.ctxEq]; unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody
      dsimp only [swapReq, wAddrs]
      rw [ite_eq_right (by decide), ite_eq_right (by decide), hFeeVal,
          es_bind _ _ _ _ _ hSw1, es_bind _ _ _ _ _ hSw2, es_bind _ _ _ _ _ hSw3,
          es_pure, es_bind _ _ _ _ _ hSw4]; rfl) hIS5
  have h5 : mockSwapAggregatorExecute wAddrs e4 swapReq = ok ((10, 2000), e5) := by
    unfold mockSwapAggregatorExecute
    have hC : (!swapReq.coMingleReserves && decide (0 < swapReq.amountIn ∧ 0 < swapReq.minOut ∧ swapReq.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ swapReq.amountOut)) = true := by
      unfold swapReq SWAP_FEE_CAP; decide
    rw [hC, requireCond_true, bind_ok,
        show HostBridge.invokeContract e4 wAddrs.swapAggregatorId "execute_strategy" _ _ = ok (StellarAsset.intValue 2000, e5) from hSwInv, bind_ok]
    simp [swapReq, hFeeVal]
  obtain ⟨e6, h6, hI6, _⟩ := hI5.stepSacTransferDirectB wCtrl wPool (1000 + 2000)
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let nextColMarket : PoolMarketState := { wMarket with cash := wMarket.cash + (1000 + 2000), totalSupplied := wMarket.totalSupplied + (1000 + 2000) }
  obtain ⟨e7, h7, hI7, _⟩ := hI6.stepInvokeWriteEmit wPool "supply" [StellarAsset.intValue (1000 + 2000)]
    poolMarketCodec ⟨1, wTokB⟩ nextColMarket "pool_supply" (StellarAsset.intValue (1000 + 2000))
    (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  let aOut : AccountPositionState := { wAccount with collateral := wAccount.collateral + (1000 + 2000), debt := wAccount.debt + 2000 }
  have hHealthy : aOut.isHealthyLtv = true := by
    unfold AccountPositionState.isHealthyLtv AccountPositionState.totalCollateralVal AccountPositionState.totalDebtVal BPS aOut wAccount; decide
  obtain ⟨e8, h8, hI8, _, _⟩ := hI7.stepStorageSetOn wCtrl controllerAccountCodec 1 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e9, h9, hI9, _⟩ := hI8.stepEmitEventOn wCtrl [.symbol "multiply".toUTF8] (StellarAsset.intValue (1000 + 2000))
  have hFlow : multiplyFlow wAddrs (.contract wUser) env req = ok ((aOut, 10, 3000), e9) := by
    unfold multiplyFlow swapLeg supplyToPoolCommitLeg
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wEnv, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    have hC1 : decide (wTokA ≠ wTokB ∧ (0 : Int) ≤ 1000 ∧ (0 : Int) < 2000 ∧ (0 : Int) ≤ 0 ∧ (0 : Int) < 2000) = true := by unfold wTokA wTokB; decide
    have hC2 : decide ((2000 : Int) - 0 ≤ wMarket.cash) = true := by unfold wMarket; decide
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok]
    simp only [req, hC1, hC2, requireCond_true, bind_ok]
    rw [show sacTransferOn env wTokB (.contract wUser) (.contract wAddrs.controllerId) 1000 = ok e2 from h2, bind_ok,
        show invokeTransferWriteEmit e2 wAddrs.poolId "create_strategy" [StellarAsset.intValue 2000] wTokA (.contract wAddrs.poolId) (.contract wAddrs.controllerId) (2000 - 0) poolMarketCodec ⟨1, wTokA⟩ nextDebtMarket "pool_strategy_borrow" (StellarAsset.intValue (2000 - 0)) = ok e3 from h3, bind_ok,
        show addInvokerTransferGrant e3 wTokA (.contract wAddrs.controllerId) (.contract wAddrs.swapAggregatorId) (2000 - 0) = ok e4 from h4, bind_ok,
        Int.sub_zero, show mockSwapAggregatorExecute wAddrs e4 swapReq = ok ((10, 2000), e5) from h5, bind_ok,
        show sacTransferOn e5 wTokB (.contract wAddrs.controllerId) (.contract wAddrs.poolId) (1000 + 2000) = ok e6 from h6, bind_ok,
        show invokeWriteEmit e6 wAddrs.poolId "supply" [StellarAsset.intValue (1000 + 2000)] poolMarketCodec ⟨1, wTokB⟩ nextColMarket "pool_supply" (StellarAsset.intValue (1000 + 2000)) = ok e7 from h7, bind_ok,
        hHealthy, requireCond_true, bind_ok,
        show storageSetOn e7 wAddrs.controllerId controllerAccountCodec 1 aOut = ok e8 from h8, bind_ok,
        show emitEventOn e8 wAddrs.controllerId [.symbol "multiply".toUTF8] (StellarAsset.intValue (1000 + 2000)) = ok e9 from h9, bind_ok]; rfl
  exact ⟨aOut, 10, 3000, e9, hFlow, hHealthy, rfl, rfl,
    hI9.sumA h0 fiveParties_sub_all (by decide), hI9.sumB h0 fiveParties_sub_all (by decide),
    by rw [hI9.balA (by w_party)]; decide, by rw [hI9.balB (by w_party)]; decide⟩

theorem defindex_deposit_and_harvest_nonvacuous :
    let env := wEnv wCtrl wUser "deposit" [wTransferGrant wTokB wUser wDefx 1000]
    let req : DeFindexDepositRequest := { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000, market := wMarket, account := wAccount }
    (∃ mOut aOut next,
      defindexDepositFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), next) ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wDefx = 0 ∧ sacBalOf wTokB next.state.store wPool = 51000) ∧
    (∃ pps nextH, defindexHarvestFlow wAddrs (.contract wUser) env (105 * 10^25) = ok (pps, nextH) ∧ pps = 105 * 10^10) := by
  intro env req
  have h0 : WitnessEnvInv env _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "deposit" [wTransferGrant wTokB wUser wDefx 1000]
  have hAuth := h0.requireAuth wUser rfl (by decide) rfl
  constructor
  · obtain ⟨e2, h2, hI2, _⟩ := h0.stepSacTransferGrantB wUser wDefx 1000 rfl rfl (by decide) (by decide) rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
    obtain ⟨e3, h3, hI3, _⟩ := hI2.stepInvokeTransferWriteEmitB wDefx "forward_deposit" [StellarAsset.intValue 1000]
      wPool 1000 vaultAccountCodec (.contract wUser) 1 "defindex_deposit" (StellarAsset.intValue 1000)
      (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [vaultAccountCodec])
    let mOut : PoolMarketState := { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
    obtain ⟨e4, h4, hI4, _⟩ := hI3.stepInvokeWriteEmit wPool "supply" [StellarAsset.intValue 1000]
      poolMarketCodec ⟨1, wTokB⟩ mOut "pool_supply" (StellarAsset.intValue 1000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
    let aOut : AccountPositionState := { wAccount with collateral := wAccount.collateral + 1000 }
    obtain ⟨e5, h5, hI5, _, _⟩ := hI4.stepStorageSetOn wCtrl controllerAccountCodec 1 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
    have hFlow : defindexDepositFlow wAddrs (.contract wUser) env req = ok ((mOut, aOut), e5) := by
      unfold defindexDepositFlow; rw [hAuth, bind_ok]
      simp only [req, wAddrs, show decide ((0 : Int) < 1000) = true by decide, requireCond_true, bind_ok]
      rw [h2, bind_ok, h3, bind_ok, h4, bind_ok, h5, bind_ok]
    exact ⟨mOut, aOut, e5, hFlow, hI5.sumB h0 allParties_sub_all (by decide),
      by rw [hI5.balB (by w_party)]; decide, by rw [hI5.balB (by w_party)]; decide⟩
  · obtain ⟨eH, hH, _, _⟩ := h0.stepEmitEventOn wDefx [.symbol "strategy".toUTF8, .symbol "harvest".toUTF8]
      (.vector [(StellarAsset.Address.contract wUser).value, StellarAsset.intValue 0, StellarAsset.intValue ((105 * 10^25 : Int) / PPS_SCALE)])
    refine ⟨(105 * 10^25 : Int) / PPS_SCALE, eH, ?_, by unfold PPS_SCALE; decide⟩
    unfold defindexHarvestFlow; rw [hAuth, bind_ok]
    simp only [wAddrs, show decide ((0 : Int) ≤ 105 * 10^25) = true by decide, requireCond_true, hH, bind_ok]

private def wFlashStore : LedgerState.Store :=
  Storage.updateSlot wStore ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩
    (some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩)

theorem pool_flash_loan_pull_nonvacuous :
    let baseEnv := wEnv wCtrl wUser "flash_loan" []
    let env : EnvState := { baseEnv with state := { baseEnv.state with store := wFlashStore } }
    let req : PoolFlashLoanRequest :=
      { hubId := 1, tokenId := wTokB, receiverId := wSwap, amount := 100,
        callback := .approveRepayment 101 1000, market := { wMarket with flashloanFeeBps := 9 } }
    SacAllowance.read (wCtx wTokB).storage wTime env.state.store (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 ∧
    flashFeeHalfUp 100 9 = 0 ∧ flashFee 100 9 = 1 ∧
    ∃ mOut next,
      poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((mOut, 1), next) ∧
      mOut.cash = 50001 ∧ mOut.revenue = 1 ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env.state.store wAddrs.allParties ∧
      sacBalOf wTokB next.state.store wPool = 50001 ∧ sacBalOf wTokB next.state.store wSwap = 49999 := by
  intro baseEnv env req
  have hFeeHalf : flashFeeHalfUp 100 9 = 0 := by unfold flashFeeHalfUp BPS; decide
  have hFeeOne : flashFee 100 9 = 1 := by unfold flashFee; rw [hFeeHalf]; decide
  have hInitSlot : wFlashStore ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by simp [wFlashStore]
  have hInitAllowZero : SacAllowance.read (wCtx wTokB).storage wTime env.state.store (.contractAddress wSwap) (.contractAddress wPool) = .ok 0 :=
    SacAllowance.read_live (wCtx wTokB).storage wTime wFlashStore (.contractAddress wSwap) (.contractAddress wPool) ⟨0, 1000⟩
      (sacAllowance_readEntry_at (sctx := (wCtx wTokB).storage) (tok := wTokB) rfl (fun _ => rfl) (by unfold SacContractBalance.Fits; decide) hInitSlot)
      (by unfold wTime; decide)
  refine ⟨hInitAllowZero, hFeeHalf, hFeeOne, ?_⟩
  have hBase := WitnessEnvInv.ofWEnv wCtrl wUser "flash_loan" []
  have hNonTemp : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal, slot.durability ≠ .temporary → wFlashStore slot = wStore slot := fun slot hNT => by
    have hNe : slot ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ := fun h => hNT (by rw [h])
    simp [wFlashStore, Storage.updateSlot, hNe]
  have h0 : WitnessEnvInv env wCtrl [⟨wCtrl, "flash_loan", []⟩, ⟨wUser, "caller", []⟩] [] wInitBal wInitBal :=
    ⟨rfl, ⟨rfl, rfl, hBase.stInv.wfA.of_nonTemp_store rfl rfl hNonTemp, hBase.stInv.wfB.of_nonTemp_store rfl rfl hNonTemp⟩⟩
  let poolInv : Auth.Invocation RuntimeVal := ⟨wPool, "flash_loan", [StellarAsset.intValue 100]⟩
  have hS0 := h0.stInv.pushFrame poolInv
  obtain ⟨st1, hPay, hIS1, _⟩ := hS0.stepNestedTransferDirectB wCtrl wPool wSwap 100
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSt1Allow : st1.store ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨0, 1000⟩, some 1000⟩ := by
    obtain ⟨_, hTr, _, hPopSt, _⟩ := nestedSacTransfer_elim hPay
    rw [hPopSt]; exact (StellarAsset.transfer_preserves_other_slots rfl hTr _ (fun _ hEq => by cases hEq)).trans hInitSlot
  let cbInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_flash_loan", [StellarAsset.intValue 100, StellarAsset.intValue 1]⟩
  have hCb0 := hIS1.pushFrame cbInv
  obtain ⟨stApp, hApp, hAppStore, hWfApp, hAppAuth, hAppTtl, hAppNoS⟩ :=
    nestedSacApprove_direct_ok (ctx := wCtx wCtrl) wSwap wPool 0 101 1000
      (wCtx_permissive wCtrl wTokB) hCb0.wfB (by rw [hCb0.authEq]; rfl) (by rw [hCb0.authEq]; rfl) (by decide) rfl
      (by rw [hCb0.authEq]; rfl) (by decide) (by w_fits) (by w_fits) (by unfold wCtx wTime; decide) (by unfold wCtx wTime; decide) hSt1Allow
  have hCbCall := ledgerCall_ok (st := st1) (callee := wSwap) (func := "execute_flash_loan")
    (args := [StellarAsset.intValue 100, StellarAsset.intValue 1])
    (by simp [LedgerState.State.activeFrames, hIS1.noSigned, hIS1.authEq]; rfl)
    (by
      show (flashCallbackBody wAddrs (wCtx wCtrl) req).run (LedgerState.pushAuthFrame cbInv st1) = (.ok .void, stApp)
      unfold flashCallbackBody; dsimp only [req, wAddrs]; rw [es_bind _ _ _ _ _ hApp]; rfl)
  let stCb := LedgerState.popAuthFrame stApp
  have hCbNonTemp : ∀ s : Storage.Slot Auth.ContractId RuntimeVal, s.durability ≠ .temporary → stCb.store s = st1.store s := fun s hNT => by
    have hNe : s ≠ ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ := fun h => hNT (by rw [h])
    change stApp.store s = _; rw [hAppStore]; simp [Storage.updateSlot, hNe, LedgerState.pushAuthFrame]
  have hAuthCb : stCb.auth = wMkAuth [poolInv, ⟨wCtrl, "flash_loan", []⟩, ⟨wUser, "caller", []⟩] [] := by
    change stApp.auth.popFrame = _; rw [hAppAuth, hCb0.authEq]; rfl
  have hNoSCb : stCb.signedAuthorization = none := by simp [stCb, LedgerState.popAuthFrame, hAppNoS]
  have hISCb : WitnessStInv stCb [poolInv, ⟨wCtrl, "flash_loan", []⟩, ⟨wUser, "caller", []⟩] [] wInitBal (updateBal wInitBal wPool wSwap 100) :=
    ⟨hAuthCb, hAppTtl.trans hIS1.ttlEq, hIS1.wfA.of_nonTemp_store hNoSCb hAppTtl hCbNonTemp,
     ⟨hNoSCb, hWfApp.ttlLive, hWfApp.noRef, hWfApp.noRefTtl, hWfApp.hasAsset, hWfApp.hasMeta, hWfApp.hasBal⟩⟩
  have hAllow101 : stCb.store ⟨wTokB, .temporary, SacAllowance.key (.contractAddress wSwap) (.contractAddress wPool)⟩ =
      some ⟨SacAllowance.encode ⟨101, 1000⟩, some 1000⟩ := by
    change stApp.store _ = _; rw [hAppStore]; simp [Storage.updateSlot]
  obtain ⟨stAllow, hAllow, hAllowStore, hWfAllow, hAllowAuth, hAllowTtl, _⟩ :=
    nestedSacAllowance_ok (ctx := wCtx wCtrl) wSwap wPool (v := ⟨101, 1000⟩) (entryTtl := some 1000)
      (wCtx_permissive wCtrl wTokB) hISCb.wfB (by rw [hISCb.authEq]; rfl) (by rw [hISCb.authEq]; rfl)
      (by w_fits) (by unfold wCtx wTime; decide) hAllow101
  obtain ⟨stPull, hPull, hWfPullB, hPullAuth, hPullTtl, hPullNoS, hPullOther⟩ :=
    nestedSacTransferFrom_direct_ok (ctx := wCtx wCtrl) wPool wSwap wPool 101 101 1000
      (wCtx_permissive wCtrl wTokB) hWfAllow (by rw [hAllowAuth, hISCb.authEq]; rfl) (by rw [hAllowAuth, hISCb.authEq]; rfl)
      (by decide) rfl (by rw [hAllowAuth, hISCb.authEq]; rfl)
      (by w_party) (by w_party) (by decide) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (by w_fits) (by w_fits)
      (by unfold wCtx wTime; decide) (by unfold wCtx wTime; decide) (by rw [hAllowStore]; exact hAllow101)
  have hISPull : WitnessStInv stPull [poolInv, ⟨wCtrl, "flash_loan", []⟩, ⟨wUser, "caller", []⟩] []
      wInitBal (updateBal (updateBal wInitBal wPool wSwap 100) wSwap wPool 101) :=
    ⟨by rw [hPullAuth, hAllowAuth, hISCb.authEq], by rw [hPullTtl, hAllowTtl, hISCb.ttlEq],
     hISCb.wfA.of_other_contract_store hPullNoS (by rw [hPullTtl, hAllowTtl]) hWfPullB.noRef
       (fun s hS => (hPullOther s (by rw [hS]; decide)).trans (by rw [hAllowStore])), hWfPullB⟩
  let nextMkt : PoolMarketState := { req.market with cash := req.market.cash + 1, revenue := req.market.revenue + 1 }
  obtain ⟨stSet, hSet, hISSet, _, _⟩ := hISPull.stepNestedStorageSet wCtrl wPool poolMarketCodec ⟨1, wTokB⟩ nextMkt
    (by decide) (by decide) (fun _ => by simp [poolMarketCodec])
  let stFin : LedgerState.State := { stSet with events := Events.record stSet.events wPool [.symbol "flash_loan".toUTF8] (StellarAsset.intValue 1) }
  have hISFin : WitnessStInv stFin _ _ _ _ := ⟨hISSet.authEq, hISSet.ttlEq, hISSet.wfA.withEvents _, hISSet.wfB.withEvents _⟩
  obtain ⟨nextEnv, hInv, hINext, _⟩ := h0.stepInvokeContract wPool "flash_loan" [StellarAsset.intValue 100] (StellarAsset.intValue 1)
    (poolFlashLoanBody wAddrs env.ctx req) rfl
    (by
      have hB0 : sacBalOf wTokB (LedgerState.pushAuthFrame poolInv env.state).store wPool = 50000 := by rw [hS0.balB (by w_party)]; decide
      have hB1 : sacBalOf wTokB st1.store wPool = 49900 := by rw [hIS1.balB (by w_party)]; decide
      have hBCb : sacBalOf wTokB stCb.store wPool = 49900 := by rw [hISCb.balB (by w_party)]; decide
      have hBPull : sacBalOf wTokB stPull.store wPool = 50001 := by rw [hISPull.balB (by w_party)]; decide
      let cbM : ExceptT HostError (StateM LedgerState.State) RuntimeVal :=
        LedgerState.call .prohibited req.receiverId "execute_flash_loan"
          [StellarAsset.intValue req.amount, StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)]
          (flashCallbackBody wAddrs (wCtx wCtrl) req)
      have hCbM : cbM.run st1 = (.ok .void, stCb) := by simpa [cbM, ExceptT.run, req, wAddrs, hFeeOne] using hCbCall
      rw [h0.ctxEq]
      change (do
        nestedSacTransfer (wCtx wCtrl) req.tokenId (.contract wAddrs.poolId) (.contract req.receiverId) req.amount
        let stAfterPayout ← getHostState
        requireHostCond (decide (sacBalOf req.tokenId stAfterPayout.store wAddrs.poolId = sacBalOf req.tokenId (LedgerState.pushAuthFrame poolInv env.state).store wAddrs.poolId - req.amount)) FLASH_REPAY_ERR
        let _ ← (LedgerState.call .prohibited req.receiverId "execute_flash_loan" [StellarAsset.intValue req.amount, StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps)] (flashCallbackBody wAddrs (wCtx wCtrl) req) : ExceptT HostError (StateM LedgerState.State) RuntimeVal)
        let stAfterCb ← getHostState
        requireHostCond (decide (sacBalOf req.tokenId stAfterCb.store wAddrs.poolId = sacBalOf req.tokenId (LedgerState.pushAuthFrame poolInv env.state).store wAddrs.poolId - req.amount)) FLASH_REPAY_ERR
        let allowed ← nestedSacAllowance (wCtx wCtrl) req.tokenId (.contract req.receiverId) (.contract wAddrs.poolId)
        requireHostCond (decide (req.amount + flashFee req.amount req.market.flashloanFeeBps ≤ allowed)) FLASH_REPAY_ERR
        nestedSacTransferFrom (wCtx wCtrl) req.tokenId (.contract wAddrs.poolId) (.contract req.receiverId) (.contract wAddrs.poolId) (req.amount + flashFee req.amount req.market.flashloanFeeBps)
        let stAfterPull ← getHostState
        requireHostCond (decide (sacBalOf req.tokenId stAfterPull.store wAddrs.poolId = sacBalOf req.tokenId (LedgerState.pushAuthFrame poolInv env.state).store wAddrs.poolId + flashFee req.amount req.market.flashloanFeeBps)) FLASH_REPAY_ERR
        nestedStorageSet (wCtx wCtrl) wAddrs.poolId poolMarketCodec ⟨req.hubId, req.tokenId⟩ { req.market with cash := req.market.cash + flashFee req.amount req.market.flashloanFeeBps, revenue := req.market.revenue + flashFee req.amount req.market.flashloanFeeBps }
        nestedEmitEvent wAddrs.poolId [.symbol "flash_loan".toUTF8] (StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps))
        pure (StellarAsset.intValue (flashFee req.amount req.market.flashloanFeeBps))).run (LedgerState.pushAuthFrame poolInv env.state) = (.ok (StellarAsset.intValue 1), stFin)
      rw [es_bind _ _ _ _ _ (by simpa [req, wAddrs] using hPay), es_get,
          es_cond (by simp only [req, wAddrs, hB1, hB0]; decide),
          es_bind _ _ _ _ _ hCbM, es_get,
          es_cond (by simp only [req, wAddrs, hBCb, hB0]; decide),
          es_bind _ _ _ _ _ (by simpa [req, wAddrs] using hAllow),
          es_cond (by simp only [req, hFeeOne]; decide),
          es_bind _ _ _ _ _ (by simpa [req, wAddrs, hFeeOne] using hPull), es_get,
          es_cond (by simp only [req, wAddrs, hFeeOne, hBPull, hB0]; decide),
          es_bind _ _ _ _ _ (by simpa [req, wAddrs, hFeeOne, nextMkt] using hSet)]
      simp only [req, wAddrs, hFeeOne]; rfl) hISFin
  have hFlow : poolFlashLoanFlow wAddrs (.contract wUser) env req = ok ((nextMkt, 1), nextEnv) := by
    unfold poolFlashLoanFlow
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wFlashStore, Storage.updateSlot, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    have hC : (req.market.isFlashloanable && decide (0 < req.amount ∧ req.amount ≤ req.market.cash ∧
        req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId)) = true := by
      unfold req wAddrs wMarket wSwap wPool wCtrl; decide
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok, hC, requireCond_true, bind_ok,
        show HostBridge.invokeContract env wAddrs.poolId "flash_loan" [StellarAsset.intValue req.amount] (poolFlashLoanBody wAddrs env.ctx req) = ok (StellarAsset.intValue 1, nextEnv) from hInv,
        bind_ok, hFeeOne]
  exact ⟨nextMkt, nextEnv, hFlow, by unfold nextMkt req wMarket; decide, by unfold nextMkt req wMarket; decide,
    hINext.sumB h0 allParties_sub_all (by decide),
    by rw [hINext.balB (by w_party)]; decide, by rw [hINext.balB (by w_party)]; decide⟩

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
  have h0 : WitnessEnvInv env _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "flash_position" []
  let debtMkt1 : PoolMarketState := { req.debtMarket with cash := req.debtMarket.cash - req.amount, totalBorrowed := req.debtMarket.totalBorrowed + req.amount }
  obtain ⟨e2, h2, hI2, _⟩ := h0.stepInvokeTransferWriteEmitB wPool "pool_borrow" [StellarAsset.intValue 1000]
    wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue 1000)
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  obtain ⟨e3, h3, hI3, _⟩ := hI2.stepSacTransferDirectB wCtrl wSwap 1000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let cbArgs : List RuntimeVal := [(StellarAsset.Address.contract wUser).value, .u64 (BitVec.ofNat 64 7),
    .contractAddress wTokB, StellarAsset.intValue 1000, StellarAsset.intValue 0, StellarAsset.intValue 1000, .contractAddress wCtrl]
  have hS0 := hI3.stInv.pushFrame ⟨wSwap, "execute_flash_position", cbArgs⟩
  obtain ⟨stCb1, hCbTr, hISCb1, _⟩ := hS0.stepNestedTransferDirectA wCtrl wSwap wCtrl 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨e4, hCbInv, hI4, _⟩ := hI3.stepInvokeContract wSwap "execute_flash_position" cbArgs .void
    (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract wAddrs.controllerId) req.colDelivered; pure RuntimeVal.void) rfl
    (by rw [hI3.ctxEq]; dsimp only [req, wAddrs]; rw [es_bind _ _ _ _ _ hCbTr]; rfl) hISCb1
  obtain ⟨e5, h5, hI5, _⟩ := hI4.stepSacTransferDirectA wCtrl wPool 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let colMkt1 : PoolMarketState := { req.colMarket with cash := req.colMarket.cash + 2000, totalSupplied := req.colMarket.totalSupplied + 2000 }
  obtain ⟨e6, h6, hI6, _⟩ := hI5.stepInvokeWriteEmit wPool "pool_supply" [StellarAsset.intValue 2000]
    poolMarketCodec ⟨1, wTokA⟩ colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  let aOut : AccountPositionState := { req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + 1000 }
  obtain ⟨e7, h7, hI7, _, _⟩ := hI6.stepStorageSetOn wCtrl controllerAccountCodec 7 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e8, h8, hI8, _⟩ := hI7.stepEmitEventOn wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  have hFlow : flashPositionFlow wAddrs (.contract wUser) env req = ok ((aOut, debtMkt1, colMkt1, 2000, 0), e8) := by
    unfold flashPositionFlow
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wEnv, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    have hC : (req.debtMarket.isFlashloanable && decide (0 < req.amount ∧ req.amount ≤ req.debtMarket.cash ∧
        req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId ∧
        0 < req.minCollateral ∧ 0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true := by
      unfold req wAddrs wMarket wSwap wPool wCtrl WAD; decide
    have hDep : sacBalOf req.colTokenId e4.state.store wAddrs.controllerId - sacBalOf req.colTokenId e3.state.store wAddrs.controllerId = 2000 := by
      change sacBalOf wTokA e4.state.store wCtrl - sacBalOf wTokA e3.state.store wCtrl = 2000
      rw [hI4.balA (by w_party), hI3.balA (by w_party)]; decide
    have hMin : decide (req.minCollateral ≤ (2000 : Int)) = true := by unfold req; decide
    have hOpen : decide (0 < ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).collateral ∧
        0 < ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).debt) = true := by
      unfold req wAccount; decide
    have hHeal : isHealthyUsdWad ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).collateral
        ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).debt
        ({ req.account with collateral := req.account.collateral + 2000, debt := req.account.debt + req.amount } : AccountPositionState).ltvBps
        req.colPriceWad req.debtPriceWad req.colDecimals req.debtDecimals = true := by
      unfold isHealthyUsdWad assetUsdWad req wAccount WAD BPS; decide
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok, hC, requireCond_true, bind_ok]; dsimp only
    rw [show invokeTransferWriteEmit env wAddrs.poolId "pool_borrow" [StellarAsset.intValue req.amount] req.debtTokenId
          (.contract wAddrs.poolId) (.contract wAddrs.controllerId) req.amount poolMarketCodec ⟨req.hubId, req.debtTokenId⟩
          debtMkt1 "pool_flash_borrow" (StellarAsset.intValue req.amount) = ok e2 from h2, bind_ok,
        show sacTransferOn e2 req.debtTokenId (.contract wAddrs.controllerId) (.contract req.receiverId) req.amount = ok e3 from h3, bind_ok,
        show HostBridge.invokeContract e3 req.receiverId "execute_flash_position"
          [(StellarAsset.Address.contract wUser).value, .u64 (BitVec.ofNat 64 req.accountId), .contractAddress req.debtTokenId,
            StellarAsset.intValue req.amount, StellarAsset.intValue 0, StellarAsset.intValue req.amount, .contractAddress wAddrs.controllerId]
          (do nestedSacTransfer e3.ctx req.colTokenId (.contract req.receiverId) (.contract wAddrs.controllerId) req.colDelivered; pure RuntimeVal.void) = ok (.void, e4) from hCbInv, bind_ok,
        hDep, hMin, requireCond_true, bind_ok,
        show sacTransferOn e4 req.colTokenId (.contract wAddrs.controllerId) (.contract wAddrs.poolId) 2000 = ok e5 from h5, bind_ok,
        show invokeWriteEmit e5 wAddrs.poolId "pool_supply" [StellarAsset.intValue 2000] poolMarketCodec ⟨req.hubId, req.colTokenId⟩
          colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000) = ok e6 from h6, bind_ok,
        hOpen, requireCond_true, bind_ok, hHeal, requireCond_true, bind_ok,
        show storageSetOn e6 wAddrs.controllerId controllerAccountCodec req.accountId aOut = ok e7 from h7, bind_ok,
        show emitEventOn e7 wAddrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0) = ok e8 from h8, bind_ok]
  exact ⟨aOut, debtMkt1, colMkt1, e8, hFlow,
    by unfold aOut req wAccount; decide, by unfold aOut req wAccount; decide,
    by unfold debtMkt1 req wMarket; decide, by unfold debtMkt1 req wMarket; decide,
    by unfold debtMkt1 req wMarket; decide, by unfold colMkt1 req wMarket; decide, by unfold colMkt1 req wMarket; decide,
    by rw [hI8.balB (by w_party), h0.balB (by w_party)]; decide,
    by rw [hI8.balA (by w_party), h0.balA (by w_party)]; decide,
    hI8.sumB h0 allParties_sub_all (by decide), hI8.sumA h0 allParties_sub_all (by decide)⟩

theorem swapAggregatorReserve_claim_sweep_nonvacuous :
    let req : SwapRequest :=
      { trader := wUser, recipient := wUser, tokenIn := wTokA, tokenOut := wTokB,
        amountIn := 2000, minOut := 1900, amountOut := 2000, feeBps := 50, prevFeeAccrued := 0,
        referralId := 7, referralFeeBps := 25, prevRefFeeAccrued := 0, prevReservedTotal := 0,
        venueId := wPool, coMingleReserves := true }
    let auth0 : SourceAccountAuth.State :=
      { source := wUser
        frames := [⟨wUser, "exec", []⟩, ⟨wUser, "root", []⟩]
        trackers := []
        invokerTrackers :=
          [ InvokerAuth.Tracker.start wUser (wTransferGrant wTokA wUser wSwap 2000),
            InvokerAuth.Tracker.start wPool (wTransferGrant wTokB wPool wSwap 2000) ] }
    let env0 : EnvState :=
      { ctx := wCtx wCtrl
        state := { store := wStore, auth := auth0, contractTtl := wContractTtl, events := #[], signedAuthorization := none } }
    ∃ env1 env2 env3 env4 env5,
      swapAggregatorReserveExecute wAddrs env0 req = ok ((10, 5, 1985), env1) ∧
      sacBalOf wTokB env1.state.store wSwap = 50015 ∧
      storageGetOn env1 wSwap swapReservedTotalCodec wTokB = ok (some 15) ∧
      env2 = { env1 with ctx := wCtx wSwap, state := { env1.state with auth := wAuthWithGrants wSwap wUser "admin_ops" [] } } ∧
      swapSweepBalanceFlow wAddrs (.contract wUser) env2 wTokB wFeeR = ok (50000, env3) ∧
      sacBalOf wTokB env3.state.store wSwap = 15 ∧
      swapClaimFeeBucketFlow wAddrs (.contract wUser) env3 .admin wTokB wFeeR = ok (10, env4) ∧
      sacBalOf wTokB env4.state.store wSwap = 5 ∧
      swapClaimFeeBucketFlow wAddrs (.contract wUser) env4 (.referral 7) wTokB wFeeR = ok (5, env5) ∧
      sacBalOf wTokB env5.state.store wSwap = 0 ∧
      swapClaimFeeBucketFlow wAddrs (.contract wUser) env5 .admin wTokB wFeeR = ok (0, env5) := by
  intro req auth0 env0
  have h0 : WitnessEnvInv env0 wCtrl [⟨wUser, "exec", []⟩, ⟨wUser, "root", []⟩]
      [InvokerAuth.Tracker.start wUser (wTransferGrant wTokA wUser wSwap 2000),
       InvokerAuth.Tracker.start wPool (wTransferGrant wTokB wPool wSwap 2000)] wInitBal wInitBal :=
    ⟨rfl, ⟨rfl, rfl, wStore_wellFormed wTokA (Or.inl rfl) _ rfl rfl rfl, wStore_wellFormed wTokB (Or.inr rfl) _ rfl rfl rfl⟩⟩
  let swapInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_strategy", [StellarAsset.intValue 2000, StellarAsset.intValue 1900]⟩
  have hS0 := h0.stInv.pushFrame swapInv
  have hSwAuth := hS0.stepNestedRequireAuth wCtrl wUser rfl (by decide) rfl
  obtain ⟨sw1, hSw1, hIS1, _⟩ := hS0.stepNestedTransferGrantA wCtrl wUser wSwap 2000
    (pre := []) (post := [⟨wPool, ⟨wTransferGrant wTokB wPool wSwap 2000, [], [⟨swapInv, none⟩]⟩⟩]) (parents := [⟨swapInv, none⟩])
    rfl rfl (by decide) (by decide) rfl (fun _ ht => by simp at ht) rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨sw2, hSw2, hIS2, _⟩ := hIS1.stepNestedTransferDirectA wCtrl wSwap wPool 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨sw3, hSw3, hIS3, _⟩ := hIS2.stepNestedTransferGrantB wCtrl wPool wSwap 2000
    (pre := [⟨wUser, ⟨wTransferGrant wTokA wUser wSwap 2000, [[]], [⟨swapInv, none⟩]⟩⟩]) (post := []) (parents := [⟨swapInv, none⟩])
    rfl rfl (by decide) (by decide) rfl (fun t ht => by simp at ht; subst ht; decide) rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨sw4, hSw4, hIS4, ⟨ttlAdm, hAdm4⟩, _⟩ := hIS3.stepNestedStorageSet wCtrl wSwap swapFeeCodec wTokB 10
    (by decide) (by decide) (fun _ => by simp [swapFeeCodec])
  obtain ⟨sw5, hSw5, hIS5, ⟨ttlRef, hRef5⟩, hO5⟩ := hIS4.stepNestedStorageSet wCtrl wSwap swapReferralFeeCodec (7, wTokB) 5
    (by decide) (by decide) (fun _ => by simp [swapReferralFeeCodec])
  obtain ⟨sw6, hSw6, hIS6, ⟨ttlRes, hRes6⟩, hO6⟩ := hIS5.stepNestedStorageSet wCtrl wSwap swapReservedTotalCodec wTokB 15
    (by decide) (by decide) (fun _ => by simp [swapReservedTotalCodec])
  obtain ⟨sw7, hSw7, hIS7, hO7⟩ := hIS6.stepNestedTransferDirectB wCtrl wSwap wUser 1985
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let sw8 : LedgerState.State := { sw7 with events := Events.record sw7.events wSwap [.symbol "swap".toUTF8] (StellarAsset.intValue 1985) }
  have hIS8 : WitnessStInv sw8 _ _ _ _ := ⟨hIS7.authEq, hIS7.ttlEq, hIS7.wfA.withEvents _, hIS7.wfB.withEvents _⟩
  have hFee10 : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
  have hFee5 : swapFeeAmount 2000 25 = 5 := by unfold swapFeeAmount BPS; decide
  obtain ⟨env1, hSwInv, hI1, hStore1⟩ := h0.stepInvokeContract wSwap "execute_strategy"
    [StellarAsset.intValue 2000, StellarAsset.intValue 1900] (StellarAsset.intValue 1985)
    (mockSwapAggregatorBody wAddrs env0.ctx { req with coMingleReserves := true }) rfl
    (by
      have hBIn0 : sacBalOf req.tokenIn (LedgerState.pushAuthFrame swapInv env0.state).store wAddrs.swapAggregatorId = 50000 := by
        change sacBalOf wTokA _ wSwap = 50000; rw [hS0.balA (by w_party)]; decide
      have hBIn1 : sacBalOf req.tokenIn sw1.store wAddrs.swapAggregatorId = 52000 := by
        change sacBalOf wTokA _ wSwap = 52000; rw [hIS1.balA (by w_party)]; decide
      have hBOut1 : sacBalOf req.tokenOut sw1.store wAddrs.swapAggregatorId = 50000 := by
        change sacBalOf wTokB _ wSwap = 50000; rw [hIS1.balB (by w_party)]; decide
      have hBIn3 : sacBalOf req.tokenIn sw3.store wAddrs.swapAggregatorId = 50000 := by
        change sacBalOf wTokA _ wSwap = 50000; rw [hIS3.balA (by w_party)]; decide
      have hBOut3 : sacBalOf req.tokenOut sw3.store wAddrs.swapAggregatorId = 52000 := by
        change sacBalOf wTokB _ wSwap = 52000; rw [hIS3.balB (by w_party)]; decide
      change (mockSwapAggregatorBody wAddrs (wCtx wCtrl) req).run _ = _
      unfold mockSwapAggregatorBody; rw [ite_eq_left (show req.coMingleReserves = true from rfl)]
      unfold mockSwapAggregatorReserveBody
      rw [es_bind _ _ _ _ _ (by simpa [req] using hSwAuth),
          es_cond (by unfold req wTokA wTokB; decide),
          es_cond (by unfold req; decide),
          es_cond (by unfold req SWAP_FEE_CAP; decide),
          es_cond (by unfold req wAddrs; decide), es_get,
          es_bind _ _ _ _ _ (by simpa [req, wAddrs] using hSw1), es_get,
          es_cond (by rw [hBIn1, hBIn0]; unfold req; decide),
          es_bind _ _ _ _ _ (by simpa [req, wAddrs] using hSw2),
          es_bind _ _ _ _ _ (by simpa [req, wAddrs] using hSw3), es_get,
          es_cond (by rw [hBIn1, hBIn3, hBOut3, hBOut1]; unfold req; decide)]
      have hRec : sacBalOf req.tokenOut sw3.store wAddrs.swapAggregatorId - sacBalOf req.tokenOut sw1.store wAddrs.swapAggregatorId = 2000 := by
        rw [hBOut3, hBOut1]; decide
      rw [es_if_true (by rw [hRec]; dsimp only [req]; rw [hFee10]; decide) _ _ _ _
            (by rw [hRec]; dsimp only [req, wAddrs]; rw [hFee10]; exact hSw4),
          es_if_true (by rw [hRec]; dsimp only [req]; rw [ite_eq_right (by decide), hFee5]; decide) _ _ _ _
            (by rw [hRec]; dsimp only [req, wAddrs]; rw [ite_eq_right (by decide), hFee5]; exact hSw5),
          es_if_true (by rw [hRec]; dsimp only [req]; rw [ite_eq_right (by decide), hFee10, hFee5]; decide) _ _ _ _
            (by rw [hRec]; dsimp only [req, wAddrs]; rw [ite_eq_right (by decide), hFee10, hFee5]; exact hSw6),
          es_cond (by rw [hRec]; dsimp only [req]; rw [ite_eq_right (by decide), hFee10, hFee5]; decide),
          es_bind _ _ _ _ _ (by rw [hRec]; dsimp only [req, wAddrs]; rw [ite_eq_right (by decide), hFee10, hFee5]; exact hSw7)]
      rw [hRec]; dsimp only [req, wAddrs]; rw [ite_eq_right (by decide), hFee10, hFee5]; rfl) hIS8
  have hExec : swapAggregatorReserveExecute wAddrs env0 req = ok ((10, 5, 1985), env1) := by
    unfold swapAggregatorReserveExecute
    have hC : decide (0 < ({ req with coMingleReserves := true } : SwapRequest).amountIn ∧
        0 < ({ req with coMingleReserves := true } : SwapRequest).minOut ∧
        0 < ({ req with coMingleReserves := true } : SwapRequest).amountOut ∧
        ({ req with coMingleReserves := true } : SwapRequest).feeBps + ({ req with coMingleReserves := true } : SwapRequest).referralFeeBps ≤ SWAP_FEE_CAP ∧
        ({ req with coMingleReserves := true } : SwapRequest).tokenIn ≠ ({ req with coMingleReserves := true } : SwapRequest).tokenOut ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠ wAddrs.swapAggregatorId ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠ ({ req with coMingleReserves := true } : SwapRequest).trader ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠ ({ req with coMingleReserves := true } : SwapRequest).recipient ∧
        ({ req with coMingleReserves := true } : SwapRequest).trader ≠ wAddrs.swapAggregatorId ∧
        ({ req with coMingleReserves := true } : SwapRequest).recipient ≠ wAddrs.swapAggregatorId) = true := by
      unfold req wAddrs SWAP_FEE_CAP; decide
    dsimp only; rw [hC, requireCond_true, bind_ok,
        show HostBridge.invokeContract env0 wAddrs.swapAggregatorId "execute_strategy" _ _ = ok (StellarAsset.intValue 1985, env1) from hSwInv, bind_ok]
    simp [req, hFee10, hFee5]
  have hBalSw1 : sacBalOf wTokB env1.state.store wSwap = 50015 := by rw [hI1.balB (by w_party)]; decide
  have hRes1 : env1.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ = some ⟨swapReservedTotalCodec.encodeValue 15, ttlRes⟩ := by
    rw [hStore1]; change sw7.store _ = _; rw [hO7 _ (by decide)]; exact hRes6
  have hAdm1 : env1.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ = some ⟨swapFeeCodec.encodeValue 10, ttlAdm⟩ := by
    rw [hStore1]; change sw7.store _ = _
    rw [hO7 _ (by decide), hO6 _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h)),
        hO5 _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h))]; exact hAdm4
  have hRef1 : env1.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ = some ⟨swapReferralFeeCodec.encodeValue 5, ttlRef⟩ := by
    rw [hStore1]; change sw7.store _ = _
    rw [hO7 _ (by decide), hO6 _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h))]; exact hRef5
  have hGetRes1 := hI1.storageGet_some hRes1 (by simp [swapReservedTotalCodec])
  let env2 : EnvState := { env1 with ctx := wCtx wSwap, state := { env1.state with auth := wAuthWithGrants wSwap wUser "admin_ops" [] } }
  have hI2 : WitnessEnvInv env2 wSwap [⟨wSwap, "admin_ops", []⟩, ⟨wUser, "caller", []⟩] [] _ _ :=
    ⟨rfl, ⟨rfl, hI1.stInv.ttlEq, hI1.stInv.wfA.withAuth _, hI1.stInv.wfB.withAuth _⟩⟩
  obtain ⟨env3, hSwTr, hI3, hO3⟩ := hI2.stepSacTransferDirectB wSwap wFeeR 50000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSweep : swapSweepBalanceFlow wAddrs (.contract wUser) env2 wTokB wFeeR = ok (50000, env3) := by
    unfold swapSweepBalanceFlow
    rw [hI2.requireAuth wUser rfl (by decide) rfl, bind_ok,
        show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true by unfold wAddrs; decide, requireCond_true, bind_ok,
        show storageGetOn env2 wAddrs.swapAggregatorId swapReservedTotalCodec wTokB = ok (some 15) from
          hI2.storageGet_some hRes1 (by simp [swapReservedTotalCodec]), bind_ok]
    dsimp only; simp only [Option.getD_some]
    rw [show decide ((0 : Int) ≤ 15) = true by decide, requireCond_true, bind_ok]
    have hB2 : sacBalOf wTokB env2.state.store wAddrs.swapAggregatorId = 50015 := hBalSw1
    simp only [hB2, show ((50015 : Int) > 15) = true by decide, ↓reduceIte, show (50015 : Int) - 15 = 50000 by decide]
    rw [show wAddrs.swapAggregatorId = wSwap from rfl, hSwTr, bind_ok]
  have hBalSw3 : sacBalOf wTokB env3.state.store wSwap = 15 := by rw [hI3.balB (by w_party)]; decide
  obtain ⟨env3a, hRemAdm, hI3a, hAdmNone3a, hO3a⟩ := hI3.stepStorageRemoveOn wSwap swapFeeCodec wTokB (by decide) (by decide)
  obtain ⟨env3b, hSetRes3b, hI3b, ⟨ttlRes3b, hRes3b⟩, hO3b⟩ := hI3a.stepStorageSetOn wSwap swapReservedTotalCodec wTokB 5
    (by decide) (by decide) (fun _ => by simp [swapReservedTotalCodec])
  obtain ⟨env4, hTr4, hI4, hO4⟩ := hI3b.stepSacTransferDirectB wSwap wFeeR 10
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hClaimAdm : swapClaimFeeBucketFlow wAddrs (.contract wUser) env3 .admin wTokB wFeeR = ok (10, env4) := by
    unfold swapClaimFeeBucketFlow
    have hAdm3 : env3.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ = some ⟨swapFeeCodec.encodeValue 10, ttlAdm⟩ := by
      rw [hO3 _ (by decide)]; exact hAdm1
    have hRes3 : env3.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ = some ⟨swapReservedTotalCodec.encodeValue 15, ttlRes⟩ := by
      rw [hO3 _ (by decide)]; exact hRes1
    rw [hI3.requireAuth wUser rfl (by decide) rfl, bind_ok,
        show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true by unfold wAddrs; decide, requireCond_true, bind_ok]
    simp only [wAddrs, hI3.storageGet_some hAdm3 (by simp [swapFeeCodec]), Option.getD_some, bind_ok,
      show ((10 : Int) > 0) = true by decide, ↓reduceIte, hI3.storageGet_some hRes3 (by simp [swapReservedTotalCodec]),
      show decide ((10 : Int) ≤ 15) = true by decide, requireCond_true, hRemAdm,
      show (15 : Int) - 10 = 5 by decide, show ((5 : Int) = 0) = false by decide, Bool.false_eq_true, hSetRes3b, hTr4]
  have hBalSw4 : sacBalOf wTokB env4.state.store wSwap = 5 := by rw [hI4.balB (by w_party)]; decide
  obtain ⟨env4a, hRemRef, hI4a, _, hO4a⟩ := hI4.stepStorageRemoveOn wSwap swapReferralFeeCodec (7, wTokB) (by decide) (by decide)
  obtain ⟨env4b, hRemRes, hI4b, _, hO4b⟩ := hI4a.stepStorageRemoveOn wSwap swapReservedTotalCodec wTokB (by decide) (by decide)
  obtain ⟨env5, hTr5, hI5, hO5'⟩ := hI4b.stepSacTransferDirectB wSwap wFeeR 5
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hClaimRef : swapClaimFeeBucketFlow wAddrs (.contract wUser) env4 (.referral 7) wTokB wFeeR = ok (5, env5) := by
    unfold swapClaimFeeBucketFlow
    have hRef4 : env4.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ = some ⟨swapReferralFeeCodec.encodeValue 5, ttlRef⟩ := by
      rw [hO4 _ (by decide), hO3b _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h)),
          hO3a _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h)), hO3 _ (by decide)]; exact hRef1
    have hRes4 : env4.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ = some ⟨swapReservedTotalCodec.encodeValue 5, ttlRes3b⟩ := by
      rw [hO4 _ (by decide)]; exact hRes3b
    rw [hI4.requireAuth wUser rfl (by decide) rfl, bind_ok,
        show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true by unfold wAddrs; decide, requireCond_true, bind_ok]
    simp only [wAddrs, hI4.storageGet_some hRef4 (by simp [swapReferralFeeCodec]), Option.getD_some, bind_ok,
      show ((5 : Int) > 0) = true by decide, ↓reduceIte, hI4.storageGet_some hRes4 (by simp [swapReservedTotalCodec]),
      show decide ((5 : Int) ≤ 5) = true by decide, requireCond_true, hRemRef, show (5 : Int) - 5 = 0 by decide, hRemRes, hTr5]
  have hBalSw5 : sacBalOf wTokB env5.state.store wSwap = 0 := by rw [hI5.balB (by w_party)]; decide
  have hIdemp : swapClaimFeeBucketFlow wAddrs (.contract wUser) env5 .admin wTokB wFeeR = ok (0, env5) := by
    unfold swapClaimFeeBucketFlow
    have hAdm5 : env5.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ = none := by
      rw [hO5' _ (by decide), hO4b _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h)),
          hO4a _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h)),
          hO4 _ (by decide), hO3b _ (fun h => tagged_ne_of_tag_ne _ _ (by decide) (congrArg Storage.Slot.key h))]; exact hAdmNone3a
    rw [hI5.requireAuth wUser rfl (by decide) rfl, bind_ok,
        show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true by unfold wAddrs; decide, requireCond_true, bind_ok]
    simp only [wAddrs, hI5.storageGet_none hAdm5, Option.getD_none, bind_ok, show ((0 : Int) > 0) = false by decide, Bool.false_eq_true, ↓reduceIte]
  exact ⟨env1, env2, env3, env4, env5, hExec, hBalSw1, hGetRes1, rfl, hSweep, hBalSw3, hClaimAdm, hBalSw4, hClaimRef, hBalSw5, hIdemp⟩

theorem migrateBlendFlow_concrete_nonvacuous :
    let req : MigrateBlendRequest :=
      { accountId := 8, hubId := 1, blendPoolId := wSwap,
        debtLegs := [⟨wTokB, 1000, 1000, wMarket⟩], withdrawLegs := [⟨wTokA, 1500, 2000, wMarket⟩],
        account := wAccount, colPriceWad := WAD, debtPriceWad := WAD, colDecimals := 7, debtDecimals := 7 }
    ∃ env0 aOut debtMkts colMkts next,
      sacBalOf wTokA env0.state.store wCtrl = 500 ∧
      migrateBlendFlow wAddrs (.contract wUser) env0 req = ok ((aOut, debtMkts, colMkts), next) ∧
      aOut.collateral = 2000 ∧ aOut.debt = 1000 ∧
      next.state.store (flashFlagSlot wCtrl) = none ∧
      sacBalOf wTokA next.state.store wCtrl = 500 ∧ sacBalOf wTokB next.state.store wCtrl = 0 ∧
      sumBalances wTokA next.state.store wAddrs.allParties = sumBalances wTokA env0.state.store wAddrs.allParties ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  have hPre := WitnessEnvInv.ofWEnv wCtrl wUser "migrate_blend" [wTransferGrant wTokA wUser wCtrl 500]
  obtain ⟨envSetup, _, hISetup, hOSetup⟩ := hPre.stepSacTransferGrantA wUser wCtrl 500
    rfl rfl (by decide) (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨env0, _, hI0, ⟨_, hAppSlot⟩, hO0⟩ := hISetup.stepStorageSetOn wCtrl blendPoolApprovedCodec wSwap true
    (by decide) (by decide) (fun _ => by simp [blendPoolApprovedCodec])
  have hBalA0 : sacBalOf wTokA env0.state.store wCtrl = 500 := by rw [hI0.balA (by w_party)]; decide
  have hBalB0 : sacBalOf wTokB env0.state.store wCtrl = 0 := by rw [hI0.balB (by w_party)]; decide
  let dm1 : PoolMarketState := { wMarket with cash := wMarket.cash - 1000, totalBorrowed := wMarket.totalBorrowed + 1000 }
  obtain ⟨e2, h2, hI2, hO2⟩ := hI0.stepInvokeTransferWriteEmitB wPool "pool_borrow" [StellarAsset.intValue 1000]
    wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ dm1 "pool_migrate_borrow" (StellarAsset.intValue 1000)
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  have hFg2 : e2.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO2 _ (by decide) (by decide), hO0 _ (by simp [flashFlagSlot, flashGuardCodec, blendPoolApprovedCodec]), hOSetup _ (by decide)]
    simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  let subRepayInv : Auth.Invocation RuntimeVal := ⟨wSwap, "submit_repay", [StellarAsset.intValue 1000]⟩
  obtain ⟨eSub, hGuard1, hISub0, hFgSub⟩ := hI2.stepWithFlashGuard
    (action := fun eG => do
      let eGrant ← addInvokerTransferGrant eG wTokB (.contract wAddrs.controllerId) (.contract wSwap) 1000
      let res ← HostBridge.invokeContract eGrant wSwap "submit_repay" [StellarAsset.intValue 1000]
        (do nestedSacTransfer eGrant.ctx wTokB (.contract wAddrs.controllerId) (.contract wSwap) 1000; pure .void)
      ok ((), res.2))
    (res := ()) hFg2
    (fun eG hIG => by
      obtain ⟨eGr, hGr, hIGr, _⟩ := hIG.stepAddGrant wTokB wCtrl wSwap 1000 rfl
      have hS0 := hIGr.stInv.pushFrame subRepayInv
      obtain ⟨stR, hR, hISR, _⟩ := hS0.stepNestedTransferGrantB wCtrl wCtrl wSwap 1000
        (pre := [⟨wUser, { root := wTransferGrant wTokA wUser wCtrl 500, consumed := [[]], frames := [⟨subRepayInv, none⟩, ⟨⟨wCtrl, "migrate_blend", []⟩, none⟩] }⟩])
        (post := []) (parents := [⟨subRepayInv, none⟩]) rfl rfl (by decide) (by decide) rfl (fun t ht => by simp at ht; subst ht; decide) rfl
        (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      obtain ⟨eOut, hInv, hIOut, _⟩ := hIGr.stepInvokeContract wSwap "submit_repay" [StellarAsset.intValue 1000] .void
        (do nestedSacTransfer eGr.ctx wTokB (.contract wAddrs.controllerId) (.contract wSwap) 1000; pure .void) rfl
        (by rw [hIGr.ctxEq]; dsimp only [wAddrs]; rw [es_bind _ _ _ _ _ hR]; rfl) hISR
      exact ⟨eOut, by simp only [wAddrs] at hGr hInv ⊢; rw [hGr, bind_ok, hInv, bind_ok], hIOut⟩)
  have hDebtLeg : migrateDebtLegStep wAddrs wSwap 1 env0 ⟨wTokB, 1000, 1000, wMarket⟩ = ok (dm1, eSub) := by
    unfold migrateDebtLegStep
    have hC : decide (0 < (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ∧
        0 ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).repayActual ∧
        (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).repayActual ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ∧
        (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).market.cash ∧
        wSwap ≠ wAddrs.poolId ∧ wSwap ≠ wAddrs.controllerId) = true := by unfold wAddrs wMarket wSwap wPool wCtrl; decide
    have hAfterB : sacBalOf wTokB eSub.state.store wAddrs.controllerId = 0 := by
      show sacBalOf wTokB eSub.state.store wCtrl = 0; rw [hISub0.balB (by w_party)]; decide
    rw [hC, requireCond_true, bind_ok]; dsimp only
    rw [show invokeTransferWriteEmit env0 wAddrs.poolId "pool_borrow" [StellarAsset.intValue 1000] wTokB (.contract wAddrs.poolId) (.contract wAddrs.controllerId) 1000 poolMarketCodec ⟨1, wTokB⟩ dm1 "pool_migrate_borrow" (StellarAsset.intValue 1000) = ok e2 from h2, bind_ok,
        hGuard1, bind_ok_pair, hAfterB, show sacBalOf wTokB env0.state.store wAddrs.controllerId = 0 from hBalB0]
    simp [requireCond, dm1]
  obtain ⟨eSw, hGuard2, hISw0, hFgSw⟩ := hISub0.stepWithFlashGuard
    (action := fun eG => do
      let res ← HostBridge.invokeContract eG wSwap "submit_withdraw" []
        (do nestedSacTransfer eG.ctx wTokA (.contract wSwap) (.contract wAddrs.controllerId) 2000; pure .void)
      ok ((), res.2))
    (res := ()) hFgSub
    (fun eG hIG => by
      have hS0 := hIG.stInv.pushFrame ⟨wSwap, "submit_withdraw", []⟩
      obtain ⟨stW, hW, hISW, _⟩ := hS0.stepNestedTransferDirectA wCtrl wSwap wCtrl 2000
        rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      obtain ⟨eOut, hInv, hIOut, _⟩ := hIG.stepInvokeContract wSwap "submit_withdraw" [] .void
        (do nestedSacTransfer eG.ctx wTokA (.contract wSwap) (.contract wAddrs.controllerId) 2000; pure .void) rfl
        (by rw [hIG.ctxEq]; dsimp only [wAddrs]; rw [es_bind _ _ _ _ _ hW]; rfl) hISW
      exact ⟨eOut, by rw [hInv, bind_ok], hIOut⟩)
  obtain ⟨e3, h3Tr, hI3, hO3⟩ := hISw0.stepSacTransferDirectA wCtrl wPool 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let cm1 : PoolMarketState := { wMarket with cash := wMarket.cash + 2000, totalSupplied := wMarket.totalSupplied + 2000 }
  obtain ⟨e4, h4, hI4, hO4⟩ := hI3.stepInvokeWriteEmit wPool "pool_supply" [StellarAsset.intValue 2000]
    poolMarketCodec ⟨1, wTokA⟩ cm1 "pool_migrate_supply" (StellarAsset.intValue 2000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  have hWdLeg : migrateWithdrawLegStep wAddrs wSwap 1 eSub ⟨wTokA, 1500, 2000, wMarket⟩ = ok (cm1, e4) := by
    unfold migrateWithdrawLegStep
    have hC1 : decide (0 < (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).sweptAmount ∧
        (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).minDeposit ≤ (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).sweptAmount ∧
        wSwap ≠ wAddrs.poolId ∧ wSwap ≠ wAddrs.controllerId) = true := by unfold wAddrs wSwap wPool wCtrl; decide
    have hBA_sub : sacBalOf wTokA eSub.state.store wAddrs.controllerId = 500 := by
      show sacBalOf wTokA eSub.state.store wCtrl = 500; rw [hISub0.balA (by w_party)]; decide
    have hBA_sw : sacBalOf wTokA eSw.state.store wAddrs.controllerId = 2500 := by
      show sacBalOf wTokA eSw.state.store wCtrl = 2500; rw [hISw0.balA (by w_party)]; decide
    rw [hC1, requireCond_true, bind_ok, hGuard2, bind_ok_pair]; dsimp only
    rw [hBA_sub, hBA_sw, show (2500 : Int) - 500 = 2000 by decide,
        show decide ((1500 : Int) ≤ 2000 ∧ (0 : Int) < 2000) = true by decide, requireCond_true, bind_ok]
    simp only [wAddrs, cm1] at h3Tr h4 ⊢; rw [h3Tr, bind_ok, h4, bind_ok]
  let aOut : AccountPositionState := { wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 }
  obtain ⟨e5, h5, hI5, _, hO5⟩ := hI4.stepStorageSetOn wCtrl controllerAccountCodec 8 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e6, h6, hI6, hO6⟩ := hI5.stepEmitEventOn wCtrl [.symbol "migrate_blend".toUTF8] (StellarAsset.intValue 2000)
  have hFg0 : env0.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO0 _ (by simp [flashFlagSlot, flashGuardCodec, blendPoolApprovedCodec]), hOSetup _ (by decide)]
    simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  have hNF0 : requireNotFlashLoaning wAddrs env0 = ok () := by
    unfold requireNotFlashLoaning
    rw [show wAddrs.controllerId = wCtrl from rfl, hI0.flagGet_none hFg0, bind_ok]; rfl
  have hP0 : env0.state.store (controllerPausedSlot wCtrl) = none := by
    rw [hO0 _ (by simp [controllerPausedSlot, blendPoolApprovedCodec]), hOSetup _ (by decide)]
    simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  have hFlow : migrateBlendFlow wAddrs (.contract wUser) env0 req = ok ((aOut, [dm1], [cm1]), e6) := by
    unfold migrateBlendFlow
    rw [requireNotPaused_of_absent hP0, bind_ok]
    have hC0 : decide ((req.debtLegs ≠ [] ∨ req.withdrawLegs ≠ []) ∧
        (req.debtLegs.map (·.tokenId)).Nodup ∧ req.debtLegs.all (fun d => decide (0 < d.cap)) ∧
        req.blendPoolId ≠ wAddrs.poolId ∧ req.blendPoolId ≠ wAddrs.controllerId ∧
        0 < req.colPriceWad ∧ 0 < req.debtPriceWad) = true := by unfold req wAddrs wSwap wPool wCtrl WAD; decide
    have hDL : migrateDebtLegs wAddrs req.blendPoolId req.hubId env0 req.debtLegs = ok ([dm1], eSub) := by
      change migrateDebtLegs wAddrs wSwap 1 env0 [⟨wTokB, 1000, 1000, wMarket⟩] = _
      unfold migrateDebtLegs; rw [hDebtLeg, bind_ok]; unfold migrateDebtLegs; rw [bind_ok]
    have hWL : migrateWithdrawLegs wAddrs req.blendPoolId req.hubId eSub req.withdrawLegs = ok ([cm1], e4) := by
      change migrateWithdrawLegs wAddrs wSwap 1 eSub [⟨wTokA, 1500, 2000, wMarket⟩] = _
      unfold migrateWithdrawLegs; rw [hWdLeg, bind_ok]; unfold migrateWithdrawLegs; rw [bind_ok]
    have hHealth : isHealthyUsdWad (wAccount.collateral + 2000) (wAccount.debt + 1000) wAccount.ltvBps WAD WAD 7 7 = true := by
      unfold isHealthyUsdWad assetUsdWad wAccount WAD BPS; decide
    rw [hI0.requireAuth wUser rfl (by decide) rfl, bind_ok, hNF0, bind_ok, hC0, requireCond_true, bind_ok,
        show storageGetOn env0 wAddrs.controllerId blendPoolApprovedCodec req.blendPoolId = ok (some true) from
          hI0.storageGet_some hAppSlot (by simp [blendPoolApprovedCodec]),
        bind_ok, Option.getD_some, show requireCond true = ok () from rfl, bind_ok,
        hDL, bind_ok_pair, hWL, bind_ok_pair]
    simp only [req, List.map, List.sum_cons, List.sum_nil, Int.add_zero]
    rw [hHealth, requireCond_true, bind_ok,
        show storageSetOn e4 wAddrs.controllerId controllerAccountCodec 8 aOut = ok e5 from h5, bind_ok,
        show emitEventOn e5 wAddrs.controllerId [.symbol "migrate_blend".toUTF8] (StellarAsset.intValue 2000) = ok e6 from h6, bind_ok]
  have hFgClear : e6.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO6, hO5 _ (by simp [flashFlagSlot, flashGuardCodec, controllerAccountCodec]), hO4 _ (by decide), hO3 _ (by decide)]; exact hFgSw
  exact ⟨env0, aOut, [dm1], [cm1], e6, hBalA0, hFlow, rfl, rfl, hFgClear,
    by rw [hI6.balA (by w_party)]; decide, by rw [hI6.balB (by w_party)]; decide,
    hI6.sumA hI0 allParties_sub_all (by decide), hI6.sumB hI0 allParties_sub_all (by decide)⟩

theorem flashPositionMultiFlow_debt_refund_concrete_nonvacuous :
    let req : FlashPositionMultiRequest :=
      { accountId := 9, hubId := 1, debtTokenId := wTokB, receiverId := wSwap,
        debtAmount := 1000, debtMarket := wMarket,
        collaterals := [⟨wTokA, 2000, 2000, wMarket⟩], refundAssets := [⟨wTokB, 150⟩],
        account := wAccount, colPriceWad := WAD, debtPriceWad := WAD, colDecimals := 7, debtDecimals := 7 }
    ∃ env0 aOut debtMktOut colMkts colAdded next,
      sacBalOf wTokB env0.state.store wCtrl = 500 ∧
      flashPositionMultiFlow wAddrs (.contract wUser) env0 req = ok ((aOut, debtMktOut, colMkts, colAdded), next) ∧
      aOut.collateral = 2000 ∧ aOut.debt = 1000 ∧ colAdded = 2000 ∧
      next.state.store (flashFlagSlot wCtrl) = none ∧
      sacBalOf wTokB next.state.store wCtrl = 500 ∧ sacBalOf wTokA next.state.store wCtrl = 0 ∧
      sumBalances wTokA next.state.store wAddrs.allParties = sumBalances wTokA env0.state.store wAddrs.allParties ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  have hPre := WitnessEnvInv.ofWEnv wCtrl wUser "flash_position" [wTransferGrant wTokB wUser wCtrl 500]
  obtain ⟨env0, _, hI0, hO0⟩ := hPre.stepSacTransferGrantB wUser wCtrl 500
    rfl rfl (by decide) (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hBalB0 : sacBalOf wTokB env0.state.store wCtrl = 500 := by rw [hI0.balB (by w_party)]; decide
  let debtMkt1 : PoolMarketState := { wMarket with cash := wMarket.cash - 1000, totalBorrowed := wMarket.totalBorrowed + 1000 }
  obtain ⟨e2, h2, hI2, hO2⟩ := hI0.stepInvokeTransferWriteEmitB wPool "pool_borrow" [StellarAsset.intValue 1000]
    wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue 1000)
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  obtain ⟨e3, h3, hI3, hO3⟩ := hI2.stepSacTransferDirectB wCtrl wSwap 1000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hFg3 : e3.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO3 _ (by decide), hO2 _ (by decide) (by decide), hO0 _ (by decide)]; simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  obtain ⟨eCb, hGuard, hICb, hFgCb⟩ := hI3.stepWithFlashGuard
    (action := fun eG => do
      let res ← HostBridge.invokeContract eG req.receiverId "execute_flash_position" []
        (do nestedTransferListToCtrl eG.ctx req.receiverId wAddrs.controllerId
              (List.map (fun c => (c.tokenId, c.delivered)) req.collaterals ++ List.map (fun r => (r.tokenId, r.delivered)) req.refundAssets)
            pure RuntimeVal.void)
      ok ((), res.2))
    (res := ()) hFg3
    (fun eG hIG => by
      have hS0 := hIG.stInv.pushFrame ⟨wSwap, "execute_flash_position", []⟩
      obtain ⟨st1, hT1, hIS1, _⟩ := hS0.stepNestedTransferDirectA wCtrl wSwap wCtrl 2000
        rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      obtain ⟨st2, hT2, hIS2, _⟩ := hIS1.stepNestedTransferDirectB wCtrl wSwap wCtrl 150
        rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      obtain ⟨eOut, hInv, hIOut, _⟩ := hIG.stepInvokeContract wSwap "execute_flash_position" [] .void
        (do nestedTransferListToCtrl eG.ctx req.receiverId wAddrs.controllerId
              (List.map (fun c => (c.tokenId, c.delivered)) req.collaterals ++ List.map (fun r => (r.tokenId, r.delivered)) req.refundAssets)
            pure RuntimeVal.void) rfl
        (by
          rw [hIG.ctxEq]; dsimp only [req, wAddrs, List.map, List.cons_append, List.nil_append]
          have hL2 : (nestedTransferListToCtrl (wCtx wCtrl) wSwap wCtrl [(wTokB, 150)]).run st1 = (.ok (), st2) := by
            unfold nestedTransferListToCtrl; rw [ite_eq_left (by decide), es_bind _ _ _ _ _ hT2]; rfl
          have hL1 : (nestedTransferListToCtrl (wCtx wCtrl) wSwap wCtrl [(wTokA, 2000), (wTokB, 150)]).run
              (LedgerState.pushAuthFrame ⟨wSwap, "execute_flash_position", []⟩ eG.state) = (.ok (), st2) := by
            unfold nestedTransferListToCtrl; rw [ite_eq_left (by decide), es_bind _ _ _ _ _ hT1]; exact hL2
          rw [es_bind _ _ _ _ _ hL1]; rfl) hIS2
      exact ⟨eOut, by dsimp only [req] at hInv ⊢; rw [hInv, bind_ok], hIOut⟩)
  obtain ⟨eCol1, hColTr, hICol1, hOCol1⟩ := hICb.stepSacTransferDirectA wCtrl wPool 2000
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let colMkt1 : PoolMarketState := { wMarket with cash := wMarket.cash + 2000, totalSupplied := wMarket.totalSupplied + 2000 }
  obtain ⟨e5, h5, hI5, hO5⟩ := hICol1.stepInvokeWriteEmit wPool "pool_supply" [StellarAsset.intValue 2000]
    poolMarketCodec ⟨1, wTokA⟩ colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  obtain ⟨e6, h6, hI6, hO6⟩ := hI5.stepSacTransferDirectB wCtrl wUser 150
    rfl rfl (by decide) rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let aOut : AccountPositionState := { wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 }
  obtain ⟨e7, h7, hI7, _, hO7⟩ := hI6.stepStorageSetOn wCtrl controllerAccountCodec 9 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e8, h8, hI8, hO8⟩ := hI7.stepEmitEventOn wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  have hColStep : collectCollateralDeposits wAddrs 1 (fun tok => sacBalOf tok e3.state.store wAddrs.controllerId)
      [⟨wTokA, 2000, 2000, wMarket⟩] eCb = ok ((2000, [colMkt1]), e5) := by
    unfold collectCollateralDeposits
    have hBA_cb : sacBalOf wTokA eCb.state.store wCtrl = 2000 := by rw [hICb.balA (by w_party)]; decide
    have hBA_3 : sacBalOf wTokA e3.state.store wCtrl = 0 := by rw [hI3.balA (by w_party)]; decide
    simp only [wAddrs, hBA_cb, hBA_3, show (2000 : Int) - 0 = 2000 by decide,
      show decide ((0 : Int) < 2000 ∧ (2000 : Int) ≤ 2000) = true by decide,
      requireCond_true, hColTr, h5, colMkt1, collectCollateralDeposits, Int.add_zero, bind_ok]
  have hRefStep : refundListedAssets wAddrs (.contract wUser) (fun tok => sacBalOf tok e3.state.store wAddrs.controllerId)
      [⟨wTokB, 150⟩] e5 = ok e6 := by
    unfold refundListedAssets
    have hBB_5 : sacBalOf wTokB e5.state.store wCtrl = 650 := by rw [hI5.balB (by w_party)]; decide
    have hBB_3 : sacBalOf wTokB e3.state.store wCtrl = 500 := by rw [hI3.balB (by w_party)]; decide
    simp only [wAddrs, hBB_5, hBB_3, show (650 : Int) - 500 = 150 by decide,
      show ((150 : Int) > 0) = true by decide, ↓reduceIte, h6, refundListedAssets, bind_ok]
  have hFg0 : env0.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO0 _ (by decide)]; simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  have hNF0 : requireNotFlashLoaning wAddrs env0 = ok () := by
    unfold requireNotFlashLoaning
    rw [show wAddrs.controllerId = wCtrl from rfl, hI0.flagGet_none hFg0, bind_ok]; rfl
  have hP0 : env0.state.store (controllerPausedSlot wCtrl) = none := by
    rw [hO0 _ (by decide)]; simp [wEnv, wStore, wCtrl, wTokA, wTokB]
  have hFlow : flashPositionMultiFlow wAddrs (.contract wUser) env0 req = ok ((aOut, debtMkt1, [colMkt1], 2000), e8) := by
    unfold flashPositionMultiFlow
    rw [requireNotPaused_of_absent hP0, bind_ok]
    have hC0 : (req.debtMarket.isFlashloanable &&
        decide (0 < req.debtAmount ∧ req.debtAmount ≤ req.debtMarket.cash ∧
          req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId ∧
          (.contract wUser : StellarAsset.Address) ≠ .contract wAddrs.controllerId ∧
          req.collaterals ≠ [] ∧ (req.collaterals.map (·.tokenId)).Nodup ∧ (req.refundAssets.map (·.tokenId)).Nodup ∧
          (∀ c ∈ req.collaterals, c.tokenId ∉ req.refundAssets.map (·.tokenId)) ∧
          (∀ c ∈ req.collaterals, 0 < c.minDeposit ∧ 0 ≤ c.delivered) ∧ (∀ r ∈ req.refundAssets, 0 ≤ r.delivered) ∧
          0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true := by unfold req wAddrs wMarket wSwap wPool wCtrl WAD; decide
    have hOpen : decide (0 < aOut.collateral ∧ 0 < aOut.debt) = true := by unfold aOut wAccount; decide
    have hHeal : isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps WAD WAD 7 7 = true := by
      unfold isHealthyUsdWad assetUsdWad aOut wAccount WAD BPS; decide
    rw [hI0.requireAuth wUser rfl (by decide) rfl, bind_ok, hNF0, bind_ok, hC0, requireCond_true, bind_ok]; dsimp only
    rw [show invokeTransferWriteEmit env0 wAddrs.poolId "pool_borrow" [StellarAsset.intValue req.debtAmount] req.debtTokenId
          (.contract wAddrs.poolId) (.contract wAddrs.controllerId) req.debtAmount poolMarketCodec ⟨req.hubId, req.debtTokenId⟩
          debtMkt1 "pool_flash_borrow" (StellarAsset.intValue req.debtAmount) = ok e2 from h2, bind_ok,
        show sacTransferOn e2 req.debtTokenId (.contract wAddrs.controllerId) (.contract req.receiverId) req.debtAmount = ok e3 from h3, bind_ok,
        hGuard, bind_ok_pair,
        show collectCollateralDeposits wAddrs req.hubId (fun tok => sacBalOf tok e3.state.store wAddrs.controllerId) req.collaterals eCb = ok ((2000, [colMkt1]), e5) from hColStep, bind_ok_pair2,
        show refundListedAssets wAddrs (.contract wUser) (fun tok => sacBalOf tok e3.state.store wAddrs.controllerId) req.refundAssets e5 = ok e6 from hRefStep, bind_ok]
    dsimp only [req]
    rw [hOpen, requireCond_true, bind_ok, hHeal, requireCond_true, bind_ok,
        show storageSetOn e6 wAddrs.controllerId controllerAccountCodec 9 aOut = ok e7 from h7, bind_ok,
        show emitEventOn e7 wAddrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0) = ok e8 from h8, bind_ok]
  have hFgClear : e8.state.store (flashFlagSlot wCtrl) = none := by
    rw [hO8, hO7 _ (by simp [flashFlagSlot, flashGuardCodec, controllerAccountCodec]), hO6 _ (by decide), hO5 _ (by decide), hOCol1 _ (by decide)]; exact hFgCb
  exact ⟨env0, aOut, debtMkt1, [colMkt1], 2000, e8, hBalB0, hFlow, rfl, rfl, rfl, hFgClear,
    by rw [hI8.balB (by w_party)]; decide, by rw [hI8.balA (by w_party)]; decide,
    hI8.sumA hI0 allParties_sub_all (by decide), hI8.sumB hI0 allParties_sub_all (by decide)⟩

theorem repayWithCollateralExpanded_same_market_close_nonvacuous :
    let m0 : PoolMarketState := { wMarket with totalBorrowed := 400 }
    let a0 : AccountPositionState := { wAccount with collateral := 1000, debt := 400 }
    let req : RepayWithCollateralExpandedRequest :=
      { accountId := 1, hubId := 1, colTokenId := wTokB, debtTokenId := wTokB,
        colAmount := 400, isSameMarket := true, swapRequested := false, closePosition := true,
        minDebtOut := 0, swappedDebtOut := 0, swapFeeBps := 0, prevSwapFeeAccrued := 0,
        colMarket := m0, debtMarket := m0, account := a0 }
    let env := wEnv wCtrl wUser "repay_with_collateral" []
    ∃ aOut colMktOut debtMktOut next,
      repayWithCollateralExpandedFlow wAddrs (.contract wUser) env req = ok ((aOut, colMktOut, debtMktOut, 400), next) ∧
      aOut.collateral = 0 ∧ aOut.debt = 0 ∧ colMktOut.cash = 49400 ∧ debtMktOut.totalBorrowed = 0 ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties = sumBalances wTokB env.state.store wAddrs.fiveParties := by
  intro m0 a0 req env
  have h0 : WitnessEnvInv env _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "repay_with_collateral" []
  let colMkt2 : PoolMarketState := { m0 with cash := m0.cash - (a0.collateral - 400), totalSupplied := m0.totalSupplied - 400 - (a0.collateral - 400) }
  let debtMkt1 : PoolMarketState := { m0 with totalBorrowed := m0.totalBorrowed - 400 }
  let aFinal : AccountPositionState := { a0 with collateral := 0, debt := a0.debt - 400 }
  obtain ⟨eW, hW, hIW, _⟩ := h0.stepInvokeTransferWriteEmitB wPool "withdraw_all" [StellarAsset.intValue (a0.collateral - 400)]
    wUser (a0.collateral - 400) poolMarketCodec ⟨1, wTokB⟩ colMkt2 "pool_withdraw" (StellarAsset.intValue (a0.collateral - 400))
    (by decide) (by decide) rfl rfl rfl rfl rfl
    (by w_party) (by w_party) (by decide) (by decide) (by unfold a0 wAccount; w_fits) (by unfold a0 wAccount; w_fits) (by unfold a0 wAccount; w_fits)
    (fun _ => by simp [poolMarketCodec])
  obtain ⟨e2, h2, hI2, _, _⟩ := hIW.stepStorageSetOn wCtrl controllerAccountCodec 1 aFinal (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e3, h3, hI3, _⟩ := hI2.stepEmitEventOn wCtrl [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue 400)
  have hFlow : repayWithCollateralExpandedFlow wAddrs (.contract wUser) env req = ok ((aFinal, colMkt2, debtMkt1, 400), e3) := by
    unfold repayWithCollateralExpandedFlow
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wEnv, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    have hC1 : decide (0 < req.colAmount ∧ req.colAmount ≤ req.account.collateral ∧ 0 < req.account.debt) = true := by unfold req a0 wAccount; decide
    have hClose : decide (req.colTokenId = req.debtTokenId ∧ req.swapRequested = false) = true := by decide
    have hHeal : ({ req.account with collateral := req.account.collateral - 400, debt := req.account.debt - 400 } : AccountPositionState).isHealthyLtv = true := by
      unfold req AccountPositionState.isHealthyLtv a0 wAccount BPS; decide
    have hDebt0 : decide (req.account.debt - 400 = 0 ∧ req.account.debtAlt = 0) = true := by unfold req a0 wAccount; decide
    have hWdLe : decide (req.account.collateral - 400 ≤ req.colMarket.cash) = true := by unfold req a0 m0 wMarket; decide
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok, hC1, requireCond_true, bind_ok, show req.isSameMarket = true from rfl]; simp only [↓reduceIte]
    rw [hClose, requireCond_true, bind_ok, show min req.colAmount req.account.debt = 400 from by unfold req a0; decide,
        hHeal, requireCond_true, bind_ok, show req.closePosition = true from rfl]; simp only [↓reduceIte]
    rw [hDebt0, requireCond_true, bind_ok, hWdLe, requireCond_true, bind_ok,
        ite_eq_left (show req.account.collateral - 400 > 0 by unfold req a0 wAccount; decide)]
    dsimp only [req, wAddrs] at hW h2 h3 ⊢
    rw [hW, bind_ok, bind_ok_triple, h2, bind_ok, h3, bind_ok]
  exact ⟨aFinal, colMkt2, debtMkt1, e3, hFlow, rfl, by unfold aFinal a0; decide,
    by unfold colMkt2 m0 a0 wMarket wAccount; decide, by unfold debtMkt1 m0; decide,
    hI3.sumB h0 fiveParties_sub_all (by unfold a0 wAccount; decide)⟩

theorem defindexWithdrawBoundedFlow_one_stroop_nonvacuous :
    let req : DeFindexBoundedWithdrawRequest :=
      { accountId := 1, hubId := 1, tokenId := wTokB, principal := 1001,
        supplyIndex := 15 * 10^26, decScale := 1, requestedAmount := 1502,
        recipient := wUser, market := wMarket, account := { wAccount with collateral := 2000, debt := 0 } }
    ∃ env0 mOut aOut isFull actualPaid next,
      defindexWithdrawBoundedFlow wAddrs (.contract wUser) env0 req = ok ((mOut, aOut, isFull, actualPaid), next) ∧
      isFull = true ∧ actualPaid = 1501 ∧ req.requestedAmount - 1 ≤ actualPaid ∧ actualPaid ≤ req.requestedAmount ∧
      next.state.store ⟨wDefx, .persistent, vaultAccountCodec.encodeKey (.contract wUser)⟩ = none ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  have hBase := WitnessEnvInv.ofWEnv wDefx wUser "defindex_withdraw" []
  obtain ⟨env0, _, hI0, _, _⟩ := hBase.stepStorageSetOn wDefx vaultAccountCodec (.contract wUser) 1 (by decide) (by decide) (fun _ => by simp [vaultAccountCodec])
  have hHalf : unscaleSupplyHalfUp 1001 (15 * 10^26) 1 = 1502 := by unfold unscaleSupplyHalfUp; decide
  have hFloor : unscaleSupplyFloor 1001 (15 * 10^26) 1 = 1501 := by unfold unscaleSupplyFloor; decide
  let mOut : PoolMarketState := { wMarket with cash := wMarket.cash - 1501, totalSupplied := wMarket.totalSupplied - 1501 }
  let aOut : AccountPositionState := { req.account with collateral := req.account.collateral - 1501 }
  obtain ⟨e2, h2, hI2, _⟩ := hI0.stepInvokeTransferWriteEmitB wPool "withdraw" [StellarAsset.intValue 1501]
    wUser 1501 poolMarketCodec ⟨1, wTokB⟩ mOut "pool_withdraw" (StellarAsset.intValue 1501)
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  obtain ⟨e3, h3, hI3, _, _⟩ := hI2.stepStorageSetOn wCtrl controllerAccountCodec 1 aOut (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨e4, h4, hI4, hVClr, _⟩ := hI3.stepStorageRemoveOn wDefx vaultAccountCodec (.contract wUser) (by decide) (by decide)
  obtain ⟨e5, h5, hI5, hO5⟩ := hI4.stepEmitEventOn wDefx [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue 1501)
  have hFlow : defindexWithdrawBoundedFlow wAddrs (.contract wUser) env0 req = ok ((mOut, aOut, true, 1501), e5) := by
    unfold defindexWithdrawBoundedFlow; dsimp only
    have hC1 : decide ((0 : Int) ≤ req.principal ∧ (0 : Int) ≤ req.supplyIndex ∧ (1 : Int) ≤ req.decScale) = true := by unfold req; decide
    have hFull : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = true := by unfold req; rw [hHalf]; decide
    have hPaid : (if decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) then
        unscaleSupplyFloor req.principal req.supplyIndex req.decScale else req.requestedAmount) = 1501 := by simp only [hFull, ↓reduceIte]; exact hFloor
    have hC2 : decide ((0 : Int) < 1501 ∧ (1501 : Int) ≤ req.account.collateral ∧ (1501 : Int) ≤ req.market.cash ∧
        req.requestedAmount ≤ unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = true := by unfold req wAccount wMarket; rw [hHalf]; decide
    have hHeal : aOut.isHealthyLtv = true := by unfold AccountPositionState.isHealthyLtv aOut req wAccount BPS; decide
    rw [hI0.requireAuth wUser rfl (by decide) rfl, bind_ok, hC1, requireCond_true, bind_ok, hPaid, hC2, requireCond_true, bind_ok,
        show invokeTransferWriteEmit env0 wAddrs.poolId "withdraw" [StellarAsset.intValue 1501] req.tokenId
          (.contract wAddrs.poolId) (.contract req.recipient) 1501 poolMarketCodec ⟨req.hubId, req.tokenId⟩ mOut "pool_withdraw" (StellarAsset.intValue 1501) = ok e2 from h2, bind_ok,
        hHeal, requireCond_true, bind_ok,
        show storageSetOn e2 wAddrs.controllerId controllerAccountCodec req.accountId aOut = ok e3 from h3, bind_ok]
    simp only [hFull, ↓reduceIte]
    rw [show storageRemoveOn e3 wAddrs.defindexId vaultAccountCodec (.contract wUser) = ok e4 from h4, bind_ok,
        show emitEventOn e4 wAddrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue 1501) = ok e5 from h5, bind_ok]
  exact ⟨env0, mOut, aOut, true, 1501, e5, hFlow, rfl, rfl, by unfold req; decide, by unfold req; decide,
    by rw [hO5]; exact hVClr, hI5.sumB hI0 allParties_sub_all (by decide)⟩

theorem noExternalDrain_multistep_nonvacuous :
    let env0 := wEnv wCtrl wUser "protocol" [wTransferGrant wTokB wUser wPool 1000]
    let st0 : ProtocolState :=
      { addrs := wAddrs, hubId := 1, tokens := [wTokA, wTokB], env := env0,
        markets := fun _ => wMarket, accounts := fun _ => wAccount,
        routerReserved := fun _ => 0, preExistingCtrl := fun _ => 0 }
    let reqS : SupplyRequest := { accountId := 1, hubId := 1, tokenId := wTokB, amount := 1000, market := wMarket, account := wAccount }
    let m1 : PoolMarketState := { wMarket with cash := wMarket.cash + 1000, totalSupplied := wMarket.totalSupplied + 1000 }
    let a1 : AccountPositionState := { wAccount with collateral := wAccount.collateral + 1000 }
    let reqB : BorrowRequest := { accountId := 1, hubId := 1, tokenId := wTokB, amount := 500, recipient := wUser, market := m1, account := a1 }
    let steps : List ProtocolStep := [.supply reqS, .borrow (.contract wUser) reqB]
    ∃ stN,
      runProtocolTrace st0 steps = ok stN ∧ GlobalSolvencyInv stN ∧
      (stN.markets wTokB).cash = 50500 ∧ sacBalOf wTokB stN.env.state.store wPool = 50500 ∧
      stN.routerReserved wTokB ≤ sacBalOf wTokB stN.env.state.store wSwap ∧
      stN.preExistingCtrl wTokB ≤ sacBalOf wTokB stN.env.state.store wCtrl ∧
      stN.accounts 99 = st0.accounts 99 := by
  intro env0 st0 reqS m1 a1 reqB steps
  have h0 : WitnessEnvInv env0 _ _ _ _ _ := WitnessEnvInv.ofWEnv wCtrl wUser "protocol" [wTransferGrant wTokB wUser wPool 1000]
  obtain ⟨s1, hS1, hIS1, hF1⟩ := h0.stepSacTransferGrantB wUser wPool 1000 rfl rfl (by decide) (by decide) rfl rfl
    (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨s2, hS2, hIS2, hF2⟩ := hIS1.stepInvokeWriteEmit wPool "supply" [StellarAsset.intValue 1000]
    poolMarketCodec ⟨1, wTokB⟩ m1 "pool_supply" (StellarAsset.intValue 1000) (by decide) (by decide) rfl rfl (fun _ => by simp [poolMarketCodec])
  obtain ⟨s3, hS3, hIS3, _, hF3⟩ := hIS2.stepStorageSetOn wCtrl controllerAccountCodec 1 a1 (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨env1, hS4, hIE1, hF4⟩ := hIS3.stepEmitEventOn wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000)
  have hP1 : env1.state.store (controllerPausedSlot wCtrl) = none := by
    rw [hF4, hF3 _ (by simp [controllerPausedSlot, controllerAccountCodec]), hF2 _ (by decide), hF1 _ (by decide)]
    simp [env0, wEnv, wStore, wCtrl, wTokA, wTokB, SacMetadata.assetKey, SacMetadata.metadataKey, SacMetadata.symbolValue]
  have hSup : controllerSupplyFlow wAddrs (.contract wUser) env0 reqS = ok ((m1, a1), env1) := by
    unfold controllerSupplyFlow
    rw [requireNotPaused_of_absent (by simp (config := { zetaDelta := true }) [wAddrs, wEnv, wStore, wCtrl, wTokA, wTokB]), bind_ok]
    rw [h0.requireAuth wUser rfl (by decide) rfl, bind_ok, show decide ((0 : Int) < reqS.amount) = true by unfold reqS; decide, requireCond_true, bind_ok]
    dsimp only [reqS, wAddrs] at hS1 hS2 hS3 hS4 ⊢
    rw [hS1, bind_ok, hS2, bind_ok, hS3, bind_ok, hS4, bind_ok]
  let st1 : ProtocolState := { st0 with env := env1, markets := updateFn st0.markets wTokB m1, accounts := updateFn st0.accounts 1 a1 }
  have hStep1 : stepProtocol st0 (.supply reqS) = ok st1 := by
    unfold stepProtocol; dsimp only [st0]
    rw [show decide (reqS.tokenId ∈ [wTokA, wTokB] ∧ reqS.hubId = 1 ∧ reqS.accountId < 2^64 ∧ reqS.market = wMarket ∧ reqS.account = wAccount) = true by simp [reqS],
        requireCond_true, bind_ok, show controllerSupplyFlow wAddrs (.contract wAddrs.userId) env0 reqS = ok ((m1, a1), env1) from hSup, bind_ok]; rfl
  let m2 : PoolMarketState := { m1 with cash := m1.cash - 500, totalBorrowed := m1.totalBorrowed + 500 }
  let a2 : AccountPositionState := { a1 with debt := a1.debt + 500 }
  obtain ⟨b2, hB2, hIB2, _⟩ := hIE1.stepInvokeTransferWriteEmitB wPool "borrow" [StellarAsset.intValue 500]
    wUser 500 poolMarketCodec ⟨1, wTokB⟩ m2 "pool_borrow" (StellarAsset.intValue 500)
    (by decide) (by decide) rfl rfl rfl rfl rfl (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits) (fun _ => by simp [poolMarketCodec])
  obtain ⟨b3, hB3, hIB3, _, _⟩ := hIB2.stepStorageSetOn wCtrl controllerAccountCodec 1 a2 (by decide) (by decide) (fun _ => by simp [controllerAccountCodec])
  obtain ⟨env2, hB4, hIE2, _⟩ := hIB3.stepEmitEventOn wCtrl [.symbol "ctrl_borrow".toUTF8] (StellarAsset.intValue 500)
  have hBor : controllerBorrowFlow wAddrs (.contract wUser) env1 reqB = ok ((m2, a2), env2) := by
    unfold controllerBorrowFlow poolOutControllerFlow
    rw [requireNotPaused_of_absent hP1, bind_ok]
    have hC : decide ((0 : Int) < reqB.amount ∧ reqB.amount ≤ reqB.market.cash) = true := by unfold reqB m1 wMarket; decide
    have hHeal : a2.isHealthyLtv = true := by unfold AccountPositionState.isHealthyLtv a2 a1 wAccount BPS; decide
    rw [hIE1.requireAuth wUser rfl (by decide) rfl, bind_ok, hC, requireCond_true, bind_ok]
    dsimp only [reqB, wAddrs] at hB2 hB3 hB4 ⊢
    rw [hB2, bind_ok, hHeal, requireCond_true, bind_ok, hB3, bind_ok, hB4, bind_ok]
  let st2 : ProtocolState := { st1 with env := env2, markets := updateFn st1.markets wTokB m2, accounts := updateFn st1.accounts 1 a2 }
  have hStep2 : stepProtocol st1 (.borrow (.contract wUser) reqB) = ok st2 := by
    unfold stepProtocol; dsimp only [st1, st0]
    have hC : decide (reqB.tokenId ∈ [wTokA, wTokB] ∧ reqB.hubId = 1 ∧ reqB.accountId < 2^64 ∧
        reqB.market = updateFn (fun _ => wMarket) wTokB m1 reqB.tokenId ∧ reqB.account = updateFn (fun _ => wAccount) 1 a1 reqB.accountId ∧
        reqB.recipient ≠ wAddrs.poolId ∧ reqB.recipient ≠ wAddrs.controllerId ∧ reqB.recipient ≠ wAddrs.swapAggregatorId ∧ reqB.recipient ∈ wAddrs.fiveParties) = true := by
      simp only [reqB, updateFn, ↓reduceIte, ProtocolAddrs.fiveParties, wAddrs]
      exact decide_eq_true ⟨by simp, trivial, by decide, trivial, trivial, by decide, by decide, by decide, by simp⟩
    rw [hC, requireCond_true, bind_ok, show controllerBorrowFlow wAddrs (.contract wUser) env1 reqB = ok ((m2, a2), env2) from hBor, bind_ok]; rfl
  have hTrace : runProtocolTrace st0 steps = ok st2 := by
    unfold steps runProtocolTrace; rw [hStep1, bind_ok]; unfold runProtocolTrace; rw [hStep2, bind_ok]; rfl
  have hInv2 : GlobalSolvencyInv st2 := by
    refine ⟨wAddrs_distinct, by change [wTokA, wTokB].Nodup; unfold wTokA wTokB; decide, fun t ht => ?_, fun t ht => ?_, fun t ht => ?_, fun t ht => ?_, fun aid => ?_⟩
    · simp only [st2, st1, st0, List.mem_cons, List.mem_nil_iff, or_false] at ht; rcases ht with rfl | rfl <;> [exact wTokA_disjoint; exact wTokB_disjoint]
    · simp only [st2, st1, st0, List.mem_cons, List.mem_nil_iff, or_false] at ht; rcases ht with rfl | rfl
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.poolId = wPool from rfl, hIE2.balA (by w_party)]; simp [updateFn, wTokA, wTokB, wMarket]; decide
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.poolId = wPool from rfl, hIE2.balB (by w_party)]; simp [updateFn, m2, m1, wMarket]; decide
    · simp only [st2, st1, st0, List.mem_cons, List.mem_nil_iff, or_false] at ht; rcases ht with rfl | rfl
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.swapAggregatorId = wSwap from rfl, hIE2.balA (by w_party)]; decide
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.swapAggregatorId = wSwap from rfl, hIE2.balB (by w_party)]; decide
    · simp only [st2, st1, st0, List.mem_cons, List.mem_nil_iff, or_false] at ht; rcases ht with rfl | rfl
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.controllerId = wCtrl from rfl, hIE2.balA (by w_party)]; decide
      · dsimp only [st2, st1, st0]; rw [show st2.addrs.controllerId = wCtrl from rfl, hIE2.balB (by w_party)]; decide
    · by_cases hA : aid = 1 <;> simp [st2, st1, st0, updateFn, hA, a2, a1, wAccount]
  exact ⟨st2, hTrace, hInv2, by simp [st2, updateFn, m2, m1, wMarket],
    by dsimp only [st2]; rw [hIE2.balB (by w_party)]; decide,
    by dsimp only [st2, st1, st0]; rw [hIE2.balB (by w_party)]; decide,
    by dsimp only [st2, st1, st0]; rw [hIE2.balB (by w_party)]; decide,
    by simp [st2, st1, st0, updateFn]⟩

end NonVacuity

end SorobanBridge.ProtocolFlows

#assert_module_standard_axioms
