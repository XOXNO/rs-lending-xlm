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

/-- Persistent storage codec for SwapAggregator accrued admin fee bucket under `swapAggregatorId`. -/
def swapFeeCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "AdminFee".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

/-- Persistent storage codec for SwapAggregator accrued referral fee bucket under `swapAggregatorId`. -/
def swapReferralFeeCodec : Storage.Codec (Nat × Auth.ContractId) RuntimeVal Int RuntimeVal HostError where
  encodeKey p := .vector [.symbol "ReferralFee".toUTF8, .u64 (BitVec.ofNat 64 p.1), .contractAddress p.2]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

/-- Persistent storage codec for SwapAggregator `ReservedTotal(tok)` under `swapAggregatorId`. -/
def swapReservedTotalCodec : Storage.Codec Auth.ContractId RuntimeVal Int RuntimeVal HostError where
  encodeKey tok := .vector [.symbol "ReservedTotal".toUTF8, .contractAddress tok]
  encodeValue amt := .int128 .signed (BitVec.ofInt 128 amt)
  decodeValue | .int128 .signed v => .ok v.toInt | _ => .error HostError.unexpectedType

/-- Persistent storage codec for Controller Blend-pool allowlist under `controllerId`. -/
def blendPoolApprovedCodec : Storage.Codec Auth.ContractId RuntimeVal Bool RuntimeVal HostError where
  encodeKey pool := .vector [.symbol "BlendPool".toUTF8, .contractAddress pool]
  encodeValue approved := .bool approved
  decodeValue | .bool b => .ok b | _ => .error HostError.unexpectedType

/-- Persistent/instance storage codec for Controller `FlashLoanOngoing` reentry guard. -/
def flashGuardCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal HostError where
  encodeKey _ := .symbol "FlashLoanOngoing".toUTF8
  encodeValue active := .bool active
  decodeValue | .bool b => .ok b | _ => .error HostError.unexpectedType

theorem swapFeeCodec_ne_reservedTotal {t1 t2 : Auth.ContractId} :
    swapFeeCodec.encodeKey t1 ≠ swapReservedTotalCodec.encodeKey t2 := by
  intro h; simp only [swapFeeCodec, swapReservedTotalCodec, RuntimeVal.vector.injEq, List.cons.injEq,
    RuntimeVal.symbol.injEq] at h
  exact absurd h.1 (by decide)

theorem swapFeeCodec_ne_referralFee {t1 : Auth.ContractId} {p : Nat × Auth.ContractId} :
    swapFeeCodec.encodeKey t1 ≠ swapReferralFeeCodec.encodeKey p := by
  intro h; simp only [swapFeeCodec, swapReferralFeeCodec, RuntimeVal.vector.injEq, List.cons.injEq,
    RuntimeVal.symbol.injEq] at h
  exact absurd h.1 (by decide)

theorem swapReferralFeeCodec_ne_reservedTotal {p : Nat × Auth.ContractId} {t : Auth.ContractId} :
    swapReferralFeeCodec.encodeKey p ≠ swapReservedTotalCodec.encodeKey t := by
  intro h; simp only [swapReferralFeeCodec, swapReservedTotalCodec, RuntimeVal.vector.injEq, List.cons.injEq,
    RuntimeVal.symbol.injEq] at h
  exact absurd h.1 (by decide)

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

/-- Persistent storage codec for DeFindex `VaultAccount(vault) ↦ accountId` under `defindexId`. -/
def vaultAccountCodec : Storage.Codec StellarAsset.Address RuntimeVal Nat RuntimeVal HostError where
  encodeKey vault := .vector [.symbol "VaultAccount".toUTF8, vault.value]
  encodeValue aid := .u64 (BitVec.ofNat 64 aid)
  decodeValue | .u64 v => .ok v.toNat | _ => .error HostError.unexpectedType

theorem vaultAccountCodec_encodeKey_injective {v₁ v₂ : StellarAsset.Address}
    (h : vaultAccountCodec.encodeKey v₁ = vaultAccountCodec.encodeKey v₂) : v₁ = v₂ := by
  cases v₁ <;> cases v₂ <;> simp [vaultAccountCodec, StellarAsset.Address.value] at h ⊢
  all_goals exact h

private def storageGetOn {Key Value DecodeError : Type} (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) : Result (Option Value) :=
  HostBridge.storageGet (withContractEnv env cid) .persistent codec key

private def nestedRequireAuth (baseCtx : LedgerState.Context) (who : StellarAsset.Address) :
    ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  match LedgerState.authorizeAddress baseCtx st who.toStrKey .current with
  | .ok nextSt => (.ok (), nextSt)
  | .error e => (.error e, st)

private theorem nestedRequireAuth_elim {baseCtx : LedgerState.Context} {who : StellarAsset.Address}
    {st nextSt : LedgerState.State}
    (h : (nestedRequireAuth baseCtx who).run st = (.ok (), nextSt)) :
    LedgerState.authorizeAddress baseCtx st who.toStrKey .current = .ok nextSt ∧
    nextSt.events = st.events ∧
    (∀ slot, slot.durability ≠ .temporary → nextSt.store slot = st.store slot) := by
  dsimp only [ExceptT.run, nestedRequireAuth] at h
  cases hA : LedgerState.authorizeAddress baseCtx st who.toStrKey .current with
  | error => rw [hA] at h; cases (Prod.mk.inj h).1
  | ok s =>
    rw [hA] at h
    have hEq : s = nextSt := (Prod.mk.inj h).2
    subst hEq
    refine ⟨rfl, LedgerState.authorizeAddress_preserves_events hA, fun slot hNT => ?_⟩
    exact LedgerState.authorizeAddress_preserves_non_nonce_slots hA slot fun key hKey =>
      hNT (hKey ▸ LedgerState.nonceSlot_durability key)

private def nestedStorageGet {Key Value DecodeError : Type} (baseCtx : LedgerState.Context)
    (calleeId : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) : ExceptT HostError (StateM LedgerState.State) (Option Value) := fun st =>
  let calleeCtx := withContractCtx baseCtx calleeId
  match Storage.get calleeCtx.storage st.store .persistent codec key with
  | .ok v => (.ok v, st)
  | .error _ => (.error (.hostError 1 1), st)

private theorem nestedStorageGet_elim {Key Value DecodeError : Type} {baseCtx : LedgerState.Context}
    {calleeId : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {v : Option Value} {st nextSt : LedgerState.State}
    (h : (nestedStorageGet baseCtx calleeId codec key).run st = (.ok v, nextSt)) :
    Storage.get (withContractCtx baseCtx calleeId).storage st.store .persistent codec key = .ok v ∧
    nextSt = st := by
  dsimp only [ExceptT.run, nestedStorageGet] at h
  cases hG : Storage.get (withContractCtx baseCtx calleeId).storage st.store .persistent codec key with
  | error => rw [hG] at h; cases (Prod.mk.inj h).1
  | ok r =>
    rw [hG] at h
    obtain ⟨hOk, rfl⟩ := Prod.mk.inj h
    cases Except.ok.inj hOk
    exact ⟨rfl, rfl⟩

private def nestedStorageRemove {Key Value DecodeError : Type} (baseCtx : LedgerState.Context)
    (calleeId : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) : ExceptT HostError (StateM LedgerState.State) Unit := fun st =>
  let calleeCtx := withContractCtx baseCtx calleeId
  match Storage.remove calleeCtx.storage st.store .persistent codec key with
  | .ok store => (.ok (), { st with store })
  | .error err => (.error (HostError.ofStorageError err), st)

private theorem nestedStorageRemove_elim {Key Value DecodeError : Type} {baseCtx : LedgerState.Context}
    {calleeId : Auth.ContractId} {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError}
    {key : Key} {st nextSt : LedgerState.State}
    (h : (nestedStorageRemove baseCtx calleeId codec key).run st = (.ok (), nextSt)) :
    nextSt.events = st.events ∧
    nextSt.store ⟨calleeId, .persistent, codec.encodeKey key⟩ = none ∧
    ∀ slot, slot ≠ ⟨calleeId, .persistent, codec.encodeKey key⟩ → nextSt.store slot = st.store slot := by
  dsimp only [ExceptT.run, nestedStorageRemove] at h
  cases hr : Storage.remove (withContractCtx baseCtx calleeId).storage st.store .persistent codec key with
  | error => rw [hr] at h; cases (Prod.mk.inj h).1
  | ok store =>
    rw [hr] at h
    have hEq : { st with store := store } = nextSt := (Prod.mk.inj h).2
    subst hEq
    have hEff := SorobanLean.Host.Storage.del_contract_data_effect _ _ _ _ _ hr
    exact ⟨rfl, hEff.1, fun slot hNe => hEff.2 slot (by simpa [withContractCtx, Storage.Context.slot] using hNe)⟩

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

private theorem storageGetOn_eq_none_of_slot_none {Key Value DecodeError : Type}
    {env : EnvState} {cid : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError} {k : Key} {opt : Option Value}
    (hNone : env.state.store ⟨cid, .persistent, codec.encodeKey k⟩ = none)
    (hGet : storageGetOn env cid codec k = ok opt) : opt = none := by
  unfold storageGetOn HostBridge.storageGet Storage.get at hGet
  cases hHas : Storage.has (withContractEnv env cid).ctx.storage (withContractEnv env cid).state.store .persistent codec k with
  | error e => simp [hHas, Result.fail_eq_vis] at hGet
  | ok b =>
    cases b
    · simp [hHas] at hGet; exact hGet.symm
    · exfalso
      unfold Storage.has at hHas
      simp only [withContractEnv, withContractCtx, Storage.Context.slot,
        SorobanLean.Host.Storage.has_contract_data_spec, SorobanLean.Host.Storage.valueAt, hNone,
        Option.map_none, Option.isSome_none] at hHas
      cases hEnf : SorobanLean.Host.Storage.enforce
          { currentContract := cid, footprint := env.ctx.storage.footprint,
            temporaryMinLiveUntil := env.ctx.storage.temporaryMinLiveUntil,
            persistentMinLiveUntil := env.ctx.storage.persistentMinLiveUntil }
          ⟨cid, .persistent, codec.encodeKey k⟩ .readOnly <;>
        simp [hEnf, Except.map] at hHas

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
    cases kind with
    | admin =>
      have hCleared : e4.state.store ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ = none := by
        have hOutsideSac : ∀ owner, (⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ :
            Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩ :=
          fun _ hEq => hTok.2.2.1 (congrArg Storage.Slot.contract hEq).symm
        rw [sacTransferOn_preserves_non_sac_slots hTr _ (by simp) hOutsideSac]
        have hNeRes : (⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ :
            Storage.Slot Auth.ContractId RuntimeVal) ≠
            ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey tokenId⟩ := by
          intro hEq; injection hEq with _ _ hK; exact swapFeeCodec_ne_reservedTotal hK
        have hE3Eq : e3.state.store ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ =
            e2.state.store ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ := by
          by_cases hZero : resOpt.getD 0 - amtOpt.getD 0 = 0
          · simp only [hZero, ↓reduceIte] at hResUpd; exact storageRemoveOn_preserves_other_slots hResUpd _ hNeRes
          · simp only [hZero, ↓reduceIte] at hResUpd; exact storageSetOn_preserves_other_slots hResUpd _ hNeRes
        rw [hE3Eq]; exact storageRemoveOn_clears_slot hRem
      refine ⟨by omega, hSum, fun prevRes hPrev hBal => ?_, fun _ => ⟨hCleared, fun caller2 claimed2 next2 hClaim2 => ?_⟩⟩
      · have hPrevEq : resOpt.getD 0 = prevRes := by
          rcases hPrev with hSome | ⟨hNone, rfl⟩
          · rw [hSome] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
          · rw [hNone] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
        rw [hTrEff.1, hE3Bal, hE2Bal, h1Bal]; omega
      · unfold swapClaimFeeBucketFlow at hClaim2
        obtain ⟨e1', h1', hClaim2⟩ := result_bind_ok hClaim2
        obtain ⟨⟨⟩, _, hClaim2⟩ := result_bind_ok hClaim2
        obtain ⟨amt2Opt, hGet2, hClaim2⟩ := result_bind_ok hClaim2
        have h1'NT : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
            slot.durability ≠ .temporary → e1'.state.store slot = e4.state.store slot :=
          fun slot hNT => HostBridge.requireAuth_preserves_non_temp_slots h1' slot hNT
        have hSlotNone : e1'.state.store ⟨addrs.swapAggregatorId, .persistent, swapFeeCodec.encodeKey tokenId⟩ = none := by
          rw [h1'NT _ (by simp)]; exact hCleared
        have hAmt2None := storageGetOn_eq_none_of_slot_none hSlotNone hGet2
        rw [hAmt2None] at hClaim2
        have hNotPos : ¬ ((Option.getD none 0 : Int) > 0) := by decide
        simp only [hNotPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hClaim2
        obtain ⟨rfl, rfl⟩ := hClaim2
        exact ⟨rfl, fun tok p => requireAuth_preserves_sacBal h1' tok p, h1'NT _ (by simp)⟩
    | referral id =>
      have hCleared : e4.state.store ⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ = none := by
        have hOutsideSac : ∀ owner, (⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ :
            Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨tokenId, .persistent, SacContractBalance.key owner⟩ :=
          fun _ hEq => hTok.2.2.1 (congrArg Storage.Slot.contract hEq).symm
        rw [sacTransferOn_preserves_non_sac_slots hTr _ (by simp) hOutsideSac]
        have hNeRes : (⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ :
            Storage.Slot Auth.ContractId RuntimeVal) ≠
            ⟨addrs.swapAggregatorId, .persistent, swapReservedTotalCodec.encodeKey tokenId⟩ := by
          intro hEq; injection hEq with _ _ hK; exact swapReferralFeeCodec_ne_reservedTotal hK
        have hE3Eq : e3.state.store ⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ =
            e2.state.store ⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ := by
          by_cases hZero : resOpt.getD 0 - amtOpt.getD 0 = 0
          · simp only [hZero, ↓reduceIte] at hResUpd; exact storageRemoveOn_preserves_other_slots hResUpd _ hNeRes
          · simp only [hZero, ↓reduceIte] at hResUpd; exact storageSetOn_preserves_other_slots hResUpd _ hNeRes
        rw [hE3Eq]; exact storageRemoveOn_clears_slot hRem
      refine ⟨by omega, hSum, fun prevRes hPrev hBal => ?_, fun _ => ⟨hCleared, fun caller2 claimed2 next2 hClaim2 => ?_⟩⟩
      · have hPrevEq : resOpt.getD 0 = prevRes := by
          rcases hPrev with hSome | ⟨hNone, rfl⟩
          · rw [hSome] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
          · rw [hNone] at hResGetEnv; simp only [ok.injEq] at hResGetEnv; subst hResGetEnv; rfl
        rw [hTrEff.1, hE3Bal, hE2Bal, h1Bal]; omega
      · unfold swapClaimFeeBucketFlow at hClaim2
        obtain ⟨e1', h1', hClaim2⟩ := result_bind_ok hClaim2
        obtain ⟨⟨⟩, _, hClaim2⟩ := result_bind_ok hClaim2
        obtain ⟨amt2Opt, hGet2, hClaim2⟩ := result_bind_ok hClaim2
        have h1'NT : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
            slot.durability ≠ .temporary → e1'.state.store slot = e4.state.store slot :=
          fun slot hNT => HostBridge.requireAuth_preserves_non_temp_slots h1' slot hNT
        have hSlotNone : e1'.state.store ⟨addrs.swapAggregatorId, .persistent, swapReferralFeeCodec.encodeKey (id, tokenId)⟩ = none := by
          rw [h1'NT _ (by simp)]; exact hCleared
        have hAmt2None := storageGetOn_eq_none_of_slot_none hSlotNone hGet2
        rw [hAmt2None] at hClaim2
        have hNotPos : ¬ ((Option.getD none 0 : Int) > 0) := by decide
        simp only [hNotPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hClaim2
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

/-! ### 3.8 Controller Blend Migration Strategy (`contracts/controller/src/strategies/migrate_blend.rs`) -/

def FLASH_GUARD_ACTIVE_ERR : UInt32 := 2001
def BLEND_POOL_NOT_APPROVED_ERR : UInt32 := 2002
def MIGRATE_EMPTY_REQUEST_ERR : UInt32 := 2003
def MIGRATE_INVALID_CAP_ERR : UInt32 := 2004

/-- Execute `action` bracketed by the persistent `FlashLoanOngoing` reentry guard,
rejecting if already active and clearing it on exit (`contracts/controller/src/external/blend.rs`). -/
def withFlashGuard {α : Type} (addrs : ProtocolAddrs) (env : EnvState)
    (action : EnvState → Result (α × EnvState)) : Result (α × EnvState) := do
  let fgOpt ← storageGetOn env addrs.controllerId flashGuardCodec ()
  let () ← requireCond (decide (fgOpt.getD false = false))
  let e1 ← storageSetOn env addrs.controllerId flashGuardCodec () true
  let (res, e2) ← action e1
  let e3 ← storageRemoveOn e2 addrs.controllerId flashGuardCodec ()
  ok (res, e3)

theorem withFlashGuard_reentry_blocked {α : Type} (addrs : ProtocolAddrs) (env : EnvState)
    (action : EnvState → Result (α × EnvState))
    (hActive : storageGetOn env addrs.controllerId flashGuardCodec () = ok (some true)) :
    withFlashGuard addrs env action = fail .panic := by
  unfold withFlashGuard
  rw [hActive, bind_ok]
  simp

private theorem withFlashGuard_ok_elim {α : Type} {addrs : ProtocolAddrs} {env next : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α}
    (hGuard : withFlashGuard addrs env action = ok (res, next)) :
    ∃ fgOpt e1 e2,
      storageGetOn env addrs.controllerId flashGuardCodec () = ok fgOpt ∧
      fgOpt.getD false = false ∧
      storageSetOn env addrs.controllerId flashGuardCodec () true = ok e1 ∧
      action e1 = ok (res, e2) ∧
      storageRemoveOn e2 addrs.controllerId flashGuardCodec () = ok next := by
  unfold withFlashGuard at hGuard
  obtain ⟨fgOpt, hGet, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨⟨⟩, hFg, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨e1, hSet, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨⟨r, e2⟩, hAct, hGuard⟩ := result_bind_ok hGuard
  obtain ⟨e3, hRem, hRet⟩ := result_bind_ok hGuard
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  exact ⟨fgOpt, e1, e2, hGet, of_decide_eq_true (requireCond_eq_ok hFg), hSet, hAct, hRem⟩

private theorem withFlashGuard_ok {α : Type} {addrs : ProtocolAddrs} {env e1 e2 e3 : EnvState}
    {action : EnvState → Result (α × EnvState)} {res : α} {fgOpt : Option Bool}
    (hGet : storageGetOn env addrs.controllerId flashGuardCodec () = ok fgOpt)
    (hFalse : fgOpt.getD false = false)
    (hSet : storageSetOn env addrs.controllerId flashGuardCodec () true = ok e1)
    (hAct : action e1 = ok (res, e2))
    (hRem : storageRemoveOn e2 addrs.controllerId flashGuardCodec () = ok e3) :
    withFlashGuard addrs env action = ok (res, e3) := by
  unfold withFlashGuard
  rw [hGet, bind_ok]
  have hReq : requireCond (decide (fgOpt.getD false = false)) = ok () := by simp [hFalse, requireCond]
  rw [hReq, bind_ok, hSet, bind_ok, hAct, bind_ok]
  change (do let e3 ← storageRemoveOn e2 addrs.controllerId flashGuardCodec (); ok (res, e3)) = ok (res, e3)
  rw [hRem, bind_ok]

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
requires caller auth, non-empty request, allowlisted `blendPoolId`, unique debt assets,
positive debt caps, debt-leg execution + refund reconciliation, withdraw-leg sweep + supply,
WAD USD solvency finalization, and `"migrate_blend"` event emission. -/
def migrateBlendFlow (addrs : ProtocolAddrs) (caller : StellarAsset.Address)
    (env : EnvState) (req : MigrateBlendRequest) :
    Result ((AccountPositionState × List PoolMarketState × List PoolMarketState) × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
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
    HostBridge.runAtomic (migrateBlendFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem migrateBlendFlow_empty_request_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (hDebtEmpty : req.debtLegs = []) (hWithdrawEmpty : req.withdrawLegs = []) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  step_auth
  simp [hDebtEmpty, hWithdrawEmpty]

theorem migrateBlendFlow_nonpos_cap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (leg : BlendDebtLeg) (hMem : leg ∈ req.debtLegs) (hNonPos : leg.cap ≤ 0) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  step_auth
  have hEx : decide (∀ x ∈ req.debtLegs, 0 < x.cap) = false := by
    simp only [decide_eq_false_iff_not, not_forall]; exact ⟨leg, hMem, by omega⟩
  simp [hEx]

private theorem okOrPanic_storageGetOn {Key Value DecodeError : Type}
    (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) :
    (∃ v, storageGetOn env cid codec key = ok v) ∨ storageGetOn env cid codec key = fail .panic := by
  unfold storageGetOn HostBridge.storageGet Storage.get
  cases hHas : Storage.has (withContractEnv env cid).ctx.storage (withContractEnv env cid).state.store .persistent codec key with
  | error e => exact Or.inr (by simp [Result.fail_eq_vis])
  | ok b =>
    cases b
    · exact Or.inl ⟨none, by simp⟩
    · cases hGet : Storage.getContractData (withContractEnv env cid).ctx.storage
          (withContractEnv env cid).state.store .persistent (codec.encodeKey key) with
      | error e => exact Or.inr (by simp [Result.fail_eq_vis])
      | ok raw =>
        cases hDec : Except.mapError Storage.Error.conversion (Except.map some (codec.decodeValue raw)) with
        | error e => exact Or.inr (by simp only [hDec, Result.fail_eq_vis])
        | ok v => exact Or.inl ⟨v, by simp only [hDec]⟩

theorem migrateBlendFlow_unapproved_pool_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : MigrateBlendRequest)
    (hNotApp : env.state.store ⟨addrs.controllerId, .persistent, blendPoolApprovedCodec.encodeKey req.blendPoolId⟩ = none) :
    HostBridge.runAtomic (migrateBlendFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold migrateBlendFlow
  rcases okOrPanic_requireAuth env caller with ⟨e1, h1⟩ | h1
  · rw [h1, bind_ok]
    rcases okOrPanic_requireCond _ with ⟨⟨⟩, hC⟩ | hC
    · rw [hC, bind_ok]
      have h1NT : e1.state.store ⟨addrs.controllerId, .persistent, blendPoolApprovedCodec.encodeKey req.blendPoolId⟩ = none := by
        rw [HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]; exact hNotApp
      rcases okOrPanic_storageGetOn e1 addrs.controllerId blendPoolApprovedCodec req.blendPoolId with ⟨appOpt, hGet⟩ | hFail
      · have hNone := storageGetOn_eq_none_of_slot_none h1NT hGet
        rw [hGet, bind_ok, hNone]; simp
      · rw [hFail]; simp
    · rw [hC]; simp
  · rw [h1]; simp

private theorem migrateDebtLegStep_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendDebtLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (hTokNeBlend : leg.tokenId ≠ blendPoolId)
    (hStep : migrateDebtLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.cap ∧ 0 ≤ leg.repayActual ∧ leg.repayActual ≤ leg.cap ∧
    mOut.cash = leg.market.cash - leg.repayActual ∧
    mOut.totalBorrowed = leg.market.totalBorrowed + leg.repayActual ∧
    mOut.totalSupplied = leg.market.totalSupplied ∧
    mOut.revenue = leg.market.revenue ∧
    next.state.store ⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ = none ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  unfold migrateDebtLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hCapPos, hRepNonneg, hRepLe, _, hBlPool, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, hRefC, hStep⟩ := result_bind_ok hStep
  have hPoolNeCtrl := dist_PC hDist
  obtain ⟨_, _, _, h2Eff, h2Sum, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨fgOpt, eG1, eG2, _, _, hGSet, hGAct, hGRem⟩ := withFlashGuard_ok_elim hGuard
  have hGClear := storageRemoveOn_clears_slot hGRem
  obtain ⟨eGrant, hGrant, hAct2⟩ := result_bind_ok hGAct
  obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hAct2
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨_, hGrantStore, _⟩ := addInvokerTransferGrant_ok hGrant
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl.symm
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eG1.state.store p = sacBalOf tok e2.state.store p :=
    fun tok hT p => storageSetOn_preserves_sacBal hT.2.1.symm hGSet p
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => storageRemoveOn_preserves_sacBal hT.2.1.symm hGRem p
  have hSubCtrlDebt : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.cap - leg.repayActual := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]
    dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.1]
    rw [show sacBalOf leg.tokenId eGrant.state.store addrs.controllerId =
        sacBalOf leg.tokenId eG1.state.store addrs.controllerId by simp [sacBalOf, hGrantStore],
      hCtrlG1 leg.tokenId hTok addrs.controllerId, (h2Eff hPoolNeCtrl).2.1]
  have hSubCtrlOther : ∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId := by
    intro tok hT hNe
    rw [hCtrlAfter tok hT addrs.controllerId, hSubSt]
    dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr addrs.controllerId]
    dsimp only [LedgerState.pushAuthFrame]
    rw [show sacBalOf tok eGrant.state.store addrs.controllerId =
        sacBalOf tok eG1.state.store addrs.controllerId by simp [sacBalOf, hGrantStore],
      hCtrlG1 tok hT addrs.controllerId, h2Other tok hNe hT.1 addrs.controllerId]
  have hSumAfter : ∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok eAfter.state.store parties = sumBalances tok env.state.store parties := by
    intro tok parties hT _ hNodup hP hC hB
    by_cases hEq : tok = leg.tokenId
    · subst hEq
      have hSubSum : sumBalances leg.tokenId stSub.store parties = sumBalances leg.tokenId eG1.state.store parties := by
        simpa [LedgerState.pushAuthFrame, hGrantStore] using
          nestedSacTransfer_conserves_sum hNodup hC hB hSubTr
      have hSubSum' : sumBalances leg.tokenId res.2.state.store parties = sumBalances leg.tokenId eG1.state.store parties := by
        rw [hSubSt]; dsimp only [LedgerState.popAuthFrame]; exact hSubSum
      rw [sumBalances_congr fun p _ => hCtrlAfter leg.tokenId hTok p, hSubSum',
        sumBalances_congr fun p _ => hCtrlG1 leg.tokenId hTok p, h2Sum parties hNodup hP hC]
    · have hMidSum : sumBalances tok res.2.state.store parties = sumBalances tok eG1.state.store parties :=
        sumBalances_congr fun p _ => by
          rw [hSubSt]; dsimp only [LedgerState.popAuthFrame]
          rw [nestedSacTransfer_preserves_other_token hEq hSubTr p]
          dsimp only [LedgerState.pushAuthFrame]
          simp [sacBalOf, hGrantStore]
      rw [sumBalances_congr fun p _ => hCtrlAfter tok hT p, hMidSum,
        sumBalances_congr fun p _ => hCtrlG1 tok hT p,
        sumBalances_congr fun p _ => h2Other tok hEq hT.1 p]
  have hRefundEq : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
      sacBalOf leg.tokenId env.state.store addrs.controllerId = leg.cap - leg.repayActual := by
    rw [hSubCtrlDebt]; omega
  by_cases hRefPos : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
      sacBalOf leg.tokenId env.state.store addrs.controllerId > 0
  · simp only [hRefPos, ↓reduceIte] at hStep
    obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep
    obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
    have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
    obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
    have hFlashNePool : (⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨hubId, leg.tokenId⟩⟩ :=
      fun hEq => hPoolNeCtrl.symm (congrArg Storage.Slot.contract hEq)
    have hFlashNeSac : ∀ owner, (⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨leg.tokenId, .persistent, SacContractBalance.key owner⟩ :=
      fun _ hEq => hTok.2.1 (congrArg Storage.Slot.contract hEq).symm
    refine ⟨hCapPos, hRepNonneg, hRepLe, by dsimp only; omega, by dsimp only; omega, rfl, rfl, ?_, ?_, ?_⟩
    · rw [h4Slot _ hFlashNePool, sacTransferOn_preserves_non_sac_slots h3 _ (by simp) hFlashNeSac]; exact hGClear
    · intro tok hT
      rw [h4Tok tok hT.1 addrs.controllerId]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [h3Eff.1, hSubCtrlDebt]; omega
      · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, hSubCtrlOther tok hT hEq]
    · intro tok parties hT hTBl hNodup hP hC hB
      rw [sumBalances_congr fun p _ => h4Tok tok hT.1 p]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [sacTransferOn_conserves_sum hNodup hC hP h3]
        exact hSumAfter leg.tokenId parties hTok hTokNeBlend hNodup hP hC hB
      · rw [sacTransferOn_preserves_other_token_sum hEq h3]
        exact hSumAfter tok parties hT hTBl hNodup hP hC hB
  · simp only [hRefPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hStep
    obtain ⟨rfl, rfl⟩ := hStep
    have hRepFull : leg.repayActual = leg.cap := by omega
    refine ⟨hCapPos, hRepNonneg, hRepLe, by dsimp only; omega, by dsimp only; omega, rfl, rfl, hGClear, ?_, hSumAfter⟩
    intro tok hT
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [hSubCtrlDebt]; omega
    · exact hSubCtrlOther tok hT hEq

private theorem migrateWithdrawLegStep_spec {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendWithdrawLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (_hTokNeBlend : leg.tokenId ≠ blendPoolId)
    (hStep : migrateWithdrawLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.sweptAmount ∧ leg.minDeposit ≤ leg.sweptAmount ∧
    mOut.cash = leg.market.cash + leg.sweptAmount ∧
    mOut.totalSupplied = leg.market.totalSupplied + leg.sweptAmount ∧
    mOut.totalBorrowed = leg.market.totalBorrowed ∧
    mOut.revenue = leg.market.revenue ∧
    next.state.store ⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ = none ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ tok parties, TokenDisjointFromContracts addrs tok → tok ≠ blendPoolId →
      parties.Nodup → addrs.poolId ∈ parties → addrs.controllerId ∈ parties → blendPoolId ∈ parties →
      sumBalances tok next.state.store parties = sumBalances tok env.state.store parties) := by
  unfold migrateWithdrawLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hSwPos, hMinLe, _, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, _, hStep⟩ := result_bind_ok hStep
  obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep
  obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨fgOpt, eG1, eG2, _, _, hGSet, hGAct, hGRem⟩ := withFlashGuard_ok_elim hGuard
  have hGClear := storageRemoveOn_clears_slot hGRem
  obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hGAct
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure, StateT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hPoolNeCtrl := dist_PC hDist
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eG1.state.store p = sacBalOf tok env.state.store p :=
    fun tok hT p => storageSetOn_preserves_sacBal hT.2.1.symm hGSet p
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => storageRemoveOn_preserves_sacBal hT.2.1.symm hGRem p
  have hSubCtrlSw : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.sweptAmount := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]
    change sacBalOf leg.tokenId stSub.store addrs.controllerId = _
    rw [hSubEff.2.1, hCtrlG1 leg.tokenId hTok addrs.controllerId]
  have hSubCtrlOther : ∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId := by
    intro tok hT hNe
    rw [hCtrlAfter tok hT addrs.controllerId, hSubSt]
    change sacBalOf tok stSub.store addrs.controllerId = _
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr addrs.controllerId]
    exact hCtrlG1 tok hT addrs.controllerId
  have hDepEq : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
      sacBalOf leg.tokenId env.state.store addrs.controllerId = leg.sweptAmount := by
    rw [hSubCtrlSw]; omega
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
  obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
  have hFlashNePool : (⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨hubId, leg.tokenId⟩⟩ :=
    fun hEq => hPoolNeCtrl.symm (congrArg Storage.Slot.contract hEq)
  have hFlashNeSac : ∀ owner, (⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ :
      Storage.Slot Auth.ContractId RuntimeVal) ≠
      ⟨leg.tokenId, .persistent, SacContractBalance.key owner⟩ :=
    fun _ hEq => hTok.2.1 (congrArg Storage.Slot.contract hEq).symm
  refine ⟨hSwPos, hMinLe, by dsimp only; omega, by dsimp only; omega, rfl, rfl, ?_, ?_, ?_⟩
  · rw [h4Slot _ hFlashNePool, sacTransferOn_preserves_non_sac_slots h3 _ (by simp) hFlashNeSac]; exact hGClear
  · intro tok hT
    rw [h4Tok tok hT.1 addrs.controllerId]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [h3Eff.1, hSubCtrlSw]; omega
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, hSubCtrlOther tok hT hEq]
  · intro tok parties hT _ hNodup hP hC hB
    rw [sumBalances_congr fun p _ => h4Tok tok hT.1 p]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [sacTransferOn_conserves_sum hNodup hC hP h3,
        sumBalances_congr fun p _ => hCtrlAfter leg.tokenId hTok p]
      have hSubSum : sumBalances leg.tokenId res.2.state.store parties = sumBalances leg.tokenId eG1.state.store parties := by
        simpa [hSubSt, LedgerState.pushAuthFrame, LedgerState.popAuthFrame] using
          nestedSacTransfer_conserves_sum hNodup hB hC hSubTr
      rw [hSubSum]; exact sumBalances_congr fun p _ => hCtrlG1 leg.tokenId hTok p
    · have hMidSum : sumBalances tok res.2.state.store parties = sumBalances tok eG1.state.store parties :=
        sumBalances_congr fun p _ => by
          rw [hSubSt]; dsimp only [LedgerState.popAuthFrame]
          rw [nestedSacTransfer_preserves_other_token hEq hSubTr p]
          rfl
      rw [sacTransferOn_preserves_other_token_sum hEq h3,
        sumBalances_congr fun p _ => hCtrlAfter tok hT p, hMidSum]
      exact sumBalances_congr fun p _ => hCtrlG1 tok hT p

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
    simp only [migrateDebtLegs, ok.injEq, Prod.mk.injEq] at hLegs
    obtain ⟨rfl, rfl⟩ := hLegs
    exact ⟨fun _ h => absurd h (by simp), fun _ h => absurd h (by simp), fun _ _ => rfl, fun _ _ _ _ _ _ _ _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateDebtLegs at hLegs
    obtain ⟨⟨m1, e1⟩, hStep, hLegs⟩ := result_bind_ok hLegs
    obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hLegs
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨hMkts, rfl⟩ := hRet
    have hLegTok := hAllTok leg (by simp)
    have hStepS := migrateDebtLegStep_spec hDist hLegTok.1 hLegTok.2 hStep
    have hRestS := ih (fun d hd => hAllTok d (by simp [hd])) hRest
    refine ⟨?_, ?_, fun tok hT => (hRestS.2.2.1 tok hT).trans (hStepS.2.2.2.2.2.2.2.2.1 tok hT),
      fun tok parties hT hTBl hNodup hP hC hB => ?_⟩
    · intro d hd; simp only [List.mem_cons] at hd
      rcases hd with rfl | hd
      · exact ⟨hStepS.1, hStepS.2.1, hStepS.2.2.1⟩
      · exact hRestS.1 d hd
    · intro m hm; rw [← hMkts] at hm; simp only [List.mem_cons] at hm
      rcases hm with rfl | hm
      · exact ⟨leg, by simp, by omega, hStepS.2.2.2.2.2.1, hStepS.2.2.2.2.2.2.1⟩
      · obtain ⟨d, hd, hEq⟩ := hRestS.2.1 m hm; exact ⟨d, by simp [hd], hEq⟩
    · rw [hRestS.2.2.2 tok parties hT hTBl hNodup hP hC hB,
        hStepS.2.2.2.2.2.2.2.2.2 tok parties hT hTBl hNodup hP hC hB]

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
    simp only [migrateWithdrawLegs, ok.injEq, Prod.mk.injEq] at hLegs
    obtain ⟨rfl, rfl⟩ := hLegs
    exact ⟨fun _ h => absurd h (by simp), fun _ h => absurd h (by simp), fun _ _ => rfl, fun _ _ _ _ _ _ _ _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateWithdrawLegs at hLegs
    obtain ⟨⟨m1, e1⟩, hStep, hLegs⟩ := result_bind_ok hLegs
    obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hLegs
    simp only [ok.injEq, Prod.mk.injEq] at hRet
    obtain ⟨hMkts, rfl⟩ := hRet
    have hLegTok := hAllTok leg (by simp)
    have hStepS := migrateWithdrawLegStep_spec hDist hLegTok.1 hLegTok.2 hStep
    have hRestS := ih (fun w hw => hAllTok w (by simp [hw])) hRest
    refine ⟨?_, ?_, fun tok hT => (hRestS.2.2.1 tok hT).trans (hStepS.2.2.2.2.2.2.2.1 tok hT),
      fun tok parties hT hTBl hNodup hP hC hB => ?_⟩
    · intro w hw; simp only [List.mem_cons] at hw
      rcases hw with rfl | hw
      · exact ⟨hStepS.1, hStepS.2.1⟩
      · exact hRestS.1 w hw
    · intro m hm; rw [← hMkts] at hm; simp only [List.mem_cons] at hm
      rcases hm with rfl | hm
      · exact ⟨leg, by simp, by omega, hStepS.2.2.2.2.1, hStepS.2.2.2.2.2.1⟩
      · obtain ⟨w, hw, hEq⟩ := hRestS.2.1 m hm; exact ⟨w, by simp [hw], hEq⟩
    · rw [hRestS.2.2.2 tok parties hT hTBl hNodup hP hC hB,
        hStepS.2.2.2.2.2.2.2.2 tok parties hT hTBl hNodup hP hC hB]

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
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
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
  let e1 ← HostBridge.requireAuth env caller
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
    HostBridge.runAtomic (flashPositionMultiFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem flashPositionMultiFlow_refund_col_overlap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : FlashPositionMultiRequest)
    (c : FlashColLeg) (hCol : c ∈ req.collaterals) (hOverlap : c.tokenId ∈ req.refundAssets.map (·.tokenId)) :
    HostBridge.runAtomic (flashPositionMultiFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold flashPositionMultiFlow; step_auth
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
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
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
  obtain ⟨_, eG1, eG2, _, _, hGSet, hGAct, hGRem⟩ := withFlashGuard_ok_elim hGuard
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
    fun tok hT p => storageSetOn_preserves_sacBal hT.2.1.symm hGSet p
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfterCb.state.store p = sacBalOf tok resCb.2.state.store p :=
    fun tok hT p => storageRemoveOn_preserves_sacBal hT.2.1.symm hGRem p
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
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs (.account caller)) env req = (.fail .panic, env) :=
  HostBridge.runAtomic_unauthorized_rolls_back caller env req _ noSigned nonempty wrong

theorem repayWithCollateralExpanded_same_market_nonzero_swap_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralExpandedRequest)
    (hSame : req.isSameMarket = true) (hSwap : req.swapRequested = true) :
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralExpandedFlow
  step_auth; step_cond
  simp [hSame, hSwap]

theorem repayWithCollateralExpanded_close_position_nonzero_debt_rollback (addrs : ProtocolAddrs)
    (caller : StellarAsset.Address) (env : EnvState) (req : RepayWithCollateralExpandedRequest)
    (hSame : req.isSameMarket = true) (hClose : req.closePosition = true)
    (hResidualDebt : req.account.debt - min req.colAmount req.account.debt > 0) :
    HostBridge.runAtomic (repayWithCollateralExpandedFlow addrs caller) env req = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; unfold repayWithCollateralExpandedFlow
  step_auth; step_cond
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
  unfold unscaleSupplyHalfUp unscaleSupplyFloor
  set u0 := (principal * supplyIndex) / RAY_SCALE
  set u1 := (principal * supplyIndex + RAY_SCALE / 2) / RAY_SCALE
  have hRPos : (0 : Int) < RAY_SCALE := by decide
  have hMod0 := Int.mul_ediv_add_emod (principal * supplyIndex) RAY_SCALE
  have hMod1 := Int.mul_ediv_add_emod (principal * supplyIndex + RAY_SCALE / 2) RAY_SCALE
  have hR0Lo := Int.emod_nonneg (principal * supplyIndex) (by decide : RAY_SCALE ≠ 0)
  have hR0Hi := Int.emod_lt_of_pos (principal * supplyIndex) hRPos
  have hR1Lo := Int.emod_nonneg (principal * supplyIndex + RAY_SCALE / 2) (by decide : RAY_SCALE ≠ 0)
  have hR1Hi := Int.emod_lt_of_pos (principal * supplyIndex + RAY_SCALE / 2) hRPos
  have hHalfR : RAY_SCALE / 2 < RAY_SCALE := by decide
  have hU1Lo : u0 ≤ u1 := by
    by_contra hLt
    have hGe1 : u0 - u1 ≥ 1 := by omega
    have hMul : RAY_SCALE * 1 ≤ RAY_SCALE * (u0 - u1) :=
      Int.mul_le_mul_of_nonneg_left hGe1 (by decide)
    rw [Int.mul_sub] at hMul; dsimp only [u0, u1] at hMul; omega
  have hU1Hi : u1 ≤ u0 + 1 := by
    by_contra hGt
    have hGe2 : u1 - u0 ≥ 2 := by omega
    have hMul : RAY_SCALE * 2 ≤ RAY_SCALE * (u1 - u0) :=
      Int.mul_le_mul_of_nonneg_left hGe2 (by decide)
    rw [Int.mul_sub] at hMul; dsimp only [u0, u1] at hMul; omega
  set q0 := u0 / decScale
  set q1 := (u1 + decScale / 2) / decScale
  have hDNe : decScale ≠ 0 := by omega
  have hDPos : 0 < decScale := by omega
  have hQ0 := Int.mul_ediv_add_emod u0 decScale
  have hQ1 := Int.mul_ediv_add_emod (u1 + decScale / 2) decScale
  have hD2 := Int.mul_ediv_add_emod decScale 2
  have hRemD2Lo := Int.emod_nonneg decScale (by decide : (2 : Int) ≠ 0)
  have hRemD2Hi := Int.emod_lt_of_pos decScale (by decide : (0 : Int) < 2)
  have hQ0Lo := Int.emod_nonneg u0 hDNe
  have hQ0Hi := Int.emod_lt_of_pos u0 hDPos
  have hQ1Lo := Int.emod_nonneg (u1 + decScale / 2) hDNe
  have hQ1Hi := Int.emod_lt_of_pos (u1 + decScale / 2) hDPos
  constructor
  · by_contra hGt
    have hGe2 : q1 - q0 ≥ 2 := by omega
    have hMul := Int.mul_le_mul_of_nonneg_left hGe2 (by omega : 0 ≤ decScale)
    rw [Int.mul_sub] at hMul; dsimp only [q0, q1] at hMul; omega
  · by_contra hLt
    have hGe1 : q0 - q1 ≥ 1 := by omega
    have hMul := Int.mul_le_mul_of_nonneg_left hGe1 (by omega : 0 ≤ decScale)
    rw [Int.mul_sub] at hMul; dsimp only [q0, q1] at hMul; omega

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
    controllerAccountCodec.encodeKey a ≠ controllerAccountCodec.encodeKey b := by
  intro h
  simp only [controllerAccountCodec, RuntimeVal.vector.injEq, List.cons.injEq, true_and,
    RuntimeVal.u64.injEq, and_true] at h
  have := congrArg BitVec.toNat h
  rw [BitVec.toNat_ofNat, BitVec.toNat_ofNat, Nat.mod_eq_of_lt ha, Nat.mod_eq_of_lt hb] at this
  exact hne this

private theorem poolOutController_bals {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {env next : EnvState} {guard : Bool} {accountId hubId : Nat} {tokenId recipient : Auth.ContractId}
    {amount : Int} {poolFunc poolTopic ctrlTopic : String}
    {nextMarket : PoolMarketState} {nextAccount : AccountPositionState}
    {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs tokenId)
    (hRecNePool : recipient ≠ addrs.poolId) (hRecNeCtrl : recipient ≠ addrs.controllerId)
    (hRecNeSw : recipient ≠ addrs.swapAggregatorId)
    (hFlow : poolOutControllerFlow addrs caller env guard accountId hubId tokenId recipient
      amount poolFunc poolTopic ctrlTopic nextMarket nextAccount = ok ((mOut, aOut), next)) :
    sacBalOf tokenId next.state.store addrs.poolId = sacBalOf tokenId env.state.store addrs.poolId - amount ∧
    sacBalOf tokenId next.state.store addrs.controllerId = sacBalOf tokenId env.state.store addrs.controllerId ∧
    sacBalOf tokenId next.state.store addrs.swapAggregatorId = sacBalOf tokenId env.state.store addrs.swapAggregatorId := by
  unfold poolOutControllerFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Eff, _, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h3 h4
  have hEff := h2Eff hRecNePool.symm
  refine ⟨?_, ?_, ?_⟩
  · rw [hTailBal tokenId hTok.2.1 addrs.poolId, hEff.1, requireAuth_preserves_sacBal h1]
  · rw [hTailBal tokenId hTok.2.1 addrs.controllerId, hEff.2.2 addrs.controllerId (dist_PC hDist).symm hRecNeCtrl.symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal tokenId hTok.2.1 addrs.swapAggregatorId,
      hEff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm hRecNeSw.symm,
      requireAuth_preserves_sacBal h1]

private theorem controllerRepay_ctrl_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : RepayRequest}
    {mOut : PoolMarketState} {aOut : AccountPositionState} {refund : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerRepayFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut, refund), next)) :
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId + min req.amountOffered req.account.debt ∧
    sacBalOf req.tokenId next.state.store addrs.controllerId =
      sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenId env.state.store addrs.swapAggregatorId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold controllerRepayFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h3Diff, _, _, h3Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h3
  obtain ⟨_, hTailBal, hTailSlot, _⟩ := commitAccountEmit_spec h4 h5
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  have h3Eff := h3Diff (dist_UP hDist).symm
  refine ⟨?_, ?_, ?_, fun slot hNT hNonSac hNonPool hNonCtrl => ?_⟩
  · rw [hTailBal req.tokenId hTok.2.1 addrs.poolId, h3Eff.1, h2Eff.2.1, requireAuth_preserves_sacBal h1]; omega
  · rw [hTailBal req.tokenId hTok.2.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_PC hDist).symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.tokenId hTok.2.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailSlot slot hNonCtrl, h3Slot slot hNT hNonSac hNonPool,
      sacTransferOn_preserves_non_sac_slots h2 slot hNT hNonSac,
      HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

private theorem controllerSupply_router_bal {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SupplyRequest} {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : controllerSupplyFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenId env.state.store addrs.swapAggregatorId := by
  unfold controllerSupplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, h3Tok, _⟩ := invokeWriteEmit_spec h3
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h4 h5
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  rw [hTailBal req.tokenId hTok.2.1 addrs.swapAggregatorId,
    h3Tok req.tokenId hTok.1 addrs.swapAggregatorId,
    h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
    requireAuth_preserves_sacBal h1]

private theorem controllerLiquidate_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : LiquidateRequest}
    {aOut : AccountPositionState} {seizedNet protFee : Int} {socialized : Bool}
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hTokDiff : req.colTokenId ≠ req.debtTokenId)
    (hNoCollapse : isSocializableBadDebt
      (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
      (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = false)
    (hFlow : controllerLiquidateFlow addrs (.contract addrs.userId) env req =
      ok ((aOut, seizedNet, protFee, socialized), next)) :
    0 ≤ aOut.collateral ∧ 0 ≤ aOut.debt ∧ aOut.collateralAlt = req.account.collateralAlt ∧
    aOut.debtAlt = req.account.debtAlt ∧ 0 ≤ req.protocolFee ∧
    req.seizedNet ≤ req.colMarket.cash ∧ req.seizedNet + req.protocolFee = req.seizedGross ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId + req.netRepay ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId =
      sacBalOf req.colTokenId env.state.store addrs.poolId - req.seizedNet ∧
    sacBalOf req.debtTokenId next.state.store addrs.controllerId =
      sacBalOf req.debtTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.colTokenId next.state.store addrs.controllerId =
      sacBalOf req.colTokenId env.state.store addrs.controllerId ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId := by
  have hSpec := controllerLiquidateFlow_conservation_and_isolation addrs env next req aOut seizedNet protFee socialized
    hDist hDebtTok hColTok hTokDiff.symm hFlow
  unfold controllerLiquidateFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hSeizCash, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨e5, finalDebt⟩, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  have hSocF : decide (req.account.debt - req.netRepay > 0 ∧
      assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals >
        assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ∧
      assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals ≤ BAD_DEBT_USD_THRESHOLD) = false := by
    simp only [decide_eq_false_iff_not]; intro h
    have hT : isSocializableBadDebt
        (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = true := by
      unfold isSocializableBadDebt; exact decide_eq_true ⟨h.2.1, h.2.2⟩
    rw [hT] at hNoCollapse; cases hNoCollapse
  simp only [hSocF, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h5
  obtain ⟨rfl, rfl⟩ := h5
  obtain ⟨_, _, _, h3Diff, _, h3Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  obtain ⟨_, _, _, h4Diff, _, h4Other, _, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h4
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h6 h7
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UP hDist)
  have h3Eff := h3Diff (dist_UP hDist).symm
  have h4Eff := h4Diff (dist_UP hDist).symm
  have hSeizC := of_decide_eq_true (requireCond_eq_ok hSeizCash)
  refine ⟨by omega, by omega, rfl, rfl, hSpec.2.2.2.2.2.2.2.2.2.1, hSeizC, req.seizedNet_add_protocolFee,
    ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.poolId,
      h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.poolId,
      h3Eff.1, h2Eff.2.1, requireAuth_preserves_sacBal h1]; omega
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.poolId, h4Eff.1,
      h3Other req.colTokenId hTokDiff hColTok.1 addrs.poolId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.controllerId,
      h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_PC hDist).symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.controllerId,
      h4Eff.2.2 addrs.controllerId (dist_PC hDist).symm (dist_UC hDist).symm,
      h3Other req.colTokenId hTokDiff hColTok.1 addrs.controllerId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.controllerId,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.debtTokenId hDebtTok.2.1 addrs.swapAggregatorId,
      h4Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.1.2.1.symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTailBal req.colTokenId hColTok.2.1 addrs.swapAggregatorId,
      h4Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_pairs hDist).1.2.2.1.symm,
      h3Other req.colTokenId hTokDiff hColTok.1 addrs.swapAggregatorId,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]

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
  obtain ⟨e1, hG, hExec⟩ := result_bind_ok hLeg
  obtain ⟨_, hGStore, _⟩ := addInvokerTransferGrant_ok hG
  unfold mockSwapAggregatorExecute at hExec
  obtain ⟨⟨⟩, hCond, hExec⟩ := result_bind_ok hExec
  have hCondB := requireCond_eq_ok hCond; rw [Bool.and_eq_true] at hCondB
  have hClassic : false = false := rfl
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
  unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody at hRun
  simp only [Bool.false_eq_true, ↓reduceIte] at hRun
  obtain ⟨⟨⟩, st1, hT1, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, st2, hT2, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, st3, hSet, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, st4, hSlip, hRun⟩ := exceptState_bind_ok hRun
  have hSlipOk : ¬ amountOut < minOut := fun hLt => by
    simp only [hLt, ↓reduceIte, throw, throwThe, MonadExceptOf.throw, ExceptT.run, ExceptT.mk] at hSlip
    cases (Prod.mk.inj hSlip).1
  have hSlipEq : st3 = st4 := by
    simp only [hSlipOk, ↓reduceIte, Pure.pure, ExceptT.pure, ExceptT.run] at hSlip
    exact (Prod.mk.inj hSlip).2
  subst hSlipEq
  obtain ⟨⟨⟩, st5, hT3, hRun⟩ := exceptState_bind_ok hRun
  obtain ⟨⟨⟩, st6, hEv, hPure⟩ := exceptState_bind_ok hRun
  dsimp only [ExceptT.run, nestedEmitEvent, Pure.pure, ExceptT.pure, StateT.pure] at hEv hPure
  have hSt5 : { st5 with events := (Events.publish st5.events addrs.swapAggregatorId [.symbol "swap".toUTF8]
      (StellarAsset.intValue amountOut)) } = st6 := (Prod.mk.inj hEv).2
  have hCh : st6 = childSt := (Prod.mk.inj hPure).2
  subst hCh; subst hSt5
  have hEff1 := (nestedSacTransfer_balance_effect hT1).2.2 (dist_CSw hDist)
  have hEff2 := (nestedSacTransfer_balance_effect hT2).2.2 (dist_SwFr hDist)
  have hEff3 := (nestedSacTransfer_balance_effect hT3).2.2 (dist_CSw hDist).symm
  have hSetBal : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p, sacBalOf tok st3.store p = sacBalOf tok st2.store p := by
    intro tok hT p
    obtain ⟨_, hSlot⟩ := nestedStorageSet_elim hSet
    exact sacBalOf_eq_of_slot_eq (hSlot _ (fun hEq => hT.2.2.1 (congrArg Storage.Slot.contract hEq)))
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
    rw [nestedSacTransfer_preserves_other_token hTokNe hT3 addrs.poolId,
      hSetBal tokenIn hTokIn addrs.poolId,
      hEff2.2.2 addrs.poolId (dist_pairs hDist).2.1.2.1 (dist_pairs hDist).2.1.2.2.1,
      hEff1.2.2 addrs.poolId (dist_PC hDist) (dist_pairs hDist).2.1.2.1]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]
  · dsimp only [LedgerState.popAuthFrame]
    rw [hEff3.2.2 addrs.poolId (dist_pairs hDist).2.1.2.1 (dist_PC hDist),
      hSetBal tokenOut hTokOut addrs.poolId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT2 addrs.poolId,
      nestedSacTransfer_preserves_other_token hTokNe.symm hT1 addrs.poolId]
    dsimp only [LedgerState.pushAuthFrame]; simp only [sacBalOf, hGStore]

private theorem supplyToPoolCommitLeg_pool_and_router_bals {addrs : ProtocolAddrs} {env next : EnvState}
    {hubId accountId : Nat} {colToken : Auth.ContractId} {colAmt : Int}
    {colMkt : PoolMarketState} {nextAccount : AccountPositionState}
    {ctrlTopic : String} {ctrlEvAmt : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs colToken)
    (hLeg : supplyToPoolCommitLeg addrs env hubId accountId colToken colAmt colMkt nextAccount ctrlTopic ctrlEvAmt = ok next) :
    sacBalOf colToken next.state.store addrs.poolId = sacBalOf colToken env.state.store addrs.poolId + colAmt ∧
    sacBalOf colToken next.state.store addrs.swapAggregatorId = sacBalOf colToken env.state.store addrs.swapAggregatorId := by
  unfold supplyToPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨⟨⟩, _, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e3, h3, h4⟩ := result_bind_ok hLeg
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, _, h2Tok, _⟩ := invokeWriteEmit_spec h2
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h3 h4
  refine ⟨?_, ?_⟩
  · rw [hTailBal colToken hTok.2.1 addrs.poolId, h2Tok colToken hTok.1 addrs.poolId, h1Eff.2.1]
  · rw [hTailBal colToken hTok.2.1 addrs.swapAggregatorId, h2Tok colToken hTok.1 addrs.swapAggregatorId,
      h1Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).2.1.2.1.symm]

private theorem repayPoolCommitLeg_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {hubId accountId : Nat} {debtToken : Auth.ContractId}
    {repayAmt netRepay excess : Int} {debtMkt : PoolMarketState} {nextAccount : AccountPositionState}
    {ctrlTopic : String}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs debtToken)
    (hSum : netRepay + excess = repayAmt)
    (hLeg : repayPoolCommitLeg addrs (.contract addrs.userId) env hubId accountId debtToken repayAmt netRepay excess
      debtMkt nextAccount ctrlTopic = ok next) :
    sacBalOf debtToken next.state.store addrs.poolId = sacBalOf debtToken env.state.store addrs.poolId + netRepay ∧
    sacBalOf debtToken next.state.store addrs.swapAggregatorId = sacBalOf debtToken env.state.store addrs.swapAggregatorId := by
  unfold repayPoolCommitLeg at hLeg
  obtain ⟨e1, h1, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e2, h2, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e3, h3, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨⟨⟩, _, hLeg⟩ := result_bind_ok hLeg
  obtain ⟨e4, h4, h5⟩ := result_bind_ok hLeg
  have h1Eff := (sacTransferOn_balance_effect h1).2.2 (dist_PC hDist).symm
  obtain ⟨_, _, _, h2Diff, _, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 (dist_UC hDist).symm
  obtain ⟨_, hTailBal, _, _⟩ := commitAccountEmit_spec h4 h5
  refine ⟨?_, ?_⟩
  · rw [hTailBal debtToken hTok.2.1 addrs.poolId,
      h3Eff.2.2 addrs.poolId (dist_PC hDist) (dist_UP hDist).symm,
      h2Eff.1, h1Eff.2.1]; omega
  · rw [hTailBal debtToken hTok.2.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).1.2.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm (dist_CSw hDist).symm,
      h1Eff.2.2 addrs.swapAggregatorId (dist_CSw hDist).symm (dist_pairs hDist).2.1.2.1.symm]

/-- Canonical 15-step state over the verified Soroban protocol flows. -/
structure ProtocolState where
  addrs : ProtocolAddrs
  hubId : Nat
  tokens : List Auth.ContractId
  env : EnvState
  markets : Auth.ContractId → PoolMarketState
  accounts : Nat → AccountPositionState
  routerReserved : Auth.ContractId → Int
  preExistingCtrl : Auth.ContractId → Int

/-- Master global solvency & reserve-isolation invariant across Pool, SwapAggregator, Controller,
and tracked lending accounts. -/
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

/-- All 15 protocol transitions wired directly to the verified host-level flows. -/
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

/-- Single transition step wired directly to the verified Soroban flows. Requires standard
non-contract-spoofing SAC counterparties, market/account consistency with `st`, router unreserved
liquidity for `swapLeg`-based strategies, and non-insolvent oracle regime (`isSocializableBadDebt = false`)
for `liquidate`. -/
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

/-- Multi-step protocol trace execution starting from `st`. -/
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
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId - req.amount ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId =
      sacBalOf req.colTokenId env.state.store addrs.poolId + colDeposit ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId := by
  unfold flashPositionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have hCB := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCB
  have ⟨_, _, hRP, hRC, _, _, _⟩ := of_decide_eq_true hCB.2
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨resCb, hCb, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e6, h6, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e7, h7, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, h8, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hRC.symm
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
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  have hTail : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok e8.state.store p = sacBalOf tok e5.state.store p := by
    intro tok hT p
    obtain ⟨e8', h8Eq, _, h8Store, _⟩ :=
      emitEventOn_spec e7 addrs.controllerId [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
    rw [h8Eq] at h8; simp only [ok.injEq] at h8; subst e8'
    rw [h8Store, storageSetOn_preserves_sacBal hT.2.1.symm h7 p, h6Tok tok hT.1 p]
  refine ⟨?_, ?_, ?_, ?_⟩
  · rw [hTail req.debtTokenId hDebtTok addrs.poolId,
      sacTransferOn_preserves_other_token hTokDiff h5 addrs.poolId,
      hCbDebt hTokDiff addrs.poolId,
      h3Eff.2.2 addrs.poolId (dist_PC hDist) hRP.symm,
      h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hTail req.colTokenId hColTok addrs.poolId, h5Eff.2.1,
      hCbColBal addrs.poolId hRP.symm (dist_PC hDist),
      sacTransferOn_preserves_other_token hTokDiff.symm h3 addrs.poolId,
      h2Other req.colTokenId hTokDiff.symm hColTok.1 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hTail req.debtTokenId hDebtTok addrs.swapAggregatorId,
      sacTransferOn_preserves_other_token hTokDiff h5 addrs.swapAggregatorId,
      hCbDebt hTokDiff addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hRecvS.symm,
      h2Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl,
      requireAuth_preserves_sacBal h1]
  · rw [hTail req.colTokenId hColTok addrs.swapAggregatorId,
      h5Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool,
      hCbColBal addrs.swapAggregatorId hRecvS.symm hSwNeCtrl,
      sacTransferOn_preserves_other_token hTokDiff.symm h3 addrs.swapAggregatorId,
      h2Other req.colTokenId hTokDiff.symm hColTok.1 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]

private theorem multiplyFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : MultiplyRequest}
    {aOut : AccountPositionState} {swapFee totalCol : Int}
    (hDist : addrs.Distinct) (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hFlow : multiplyFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, totalCol), next)) :
    0 < req.debtAmount ∧ 0 ≤ req.strategyFee ∧ req.strategyFee < req.debtAmount ∧
    req.debtAmount - req.strategyFee ≤ req.debtMarket.cash ∧ 0 ≤ req.initialCol ∧ 0 < req.swappedColOut ∧
    totalCol = req.initialCol + req.swappedColOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.debtAmount - req.strategyFee ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId - (req.debtAmount - req.strategyFee) ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId =
      sacBalOf req.colTokenId env.state.store addrs.poolId + totalCol ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId + ((req.debtAmount - req.strategyFee) - swapFee) ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId - req.swappedColOut := by
  unfold multiplyFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hInitPos, hDebtPos, hFeeNN, hFeeLt⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow
  have hLeCash := of_decide_eq_true (requireCond_eq_ok hC2)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, colOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UC hDist)
  obtain ⟨_, _, _, h3Diff, _, h3Other, _, _⟩ := invokeTransferWriteEmit_spec hDebtTok.1 h3
  have h3Eff := h3Diff (dist_PC hDist)
  have hSwSpec := swapLeg_spec hDist hDebtTok hColTok hTokDiff hSw
  obtain ⟨hSwIn, hSwOut, hSwPoolIn, hSwPoolOut⟩ := swapLeg_pool_and_router_bals hDist hDebtTok hColTok hTokDiff hSw
  obtain ⟨hLegPool, hLegSw⟩ := supplyToPoolCommitLeg_pool_and_router_bals hDist hColTok hLeg
  obtain ⟨_, hMinPos, hMinLe, rfl, hSfNN, hSfLe, _, _, _, _, _⟩ := hSwSpec
  obtain ⟨_, hLegOther, _, _, _, _⟩ := supplyToPoolCommitLeg_spec hDist hColTok hLeg
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  refine ⟨hDebtPos, hFeeNN, hFeeLt, hLeCash, hInitPos, by omega, rfl, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.debtTokenId hTokDiff hDebtTok.1 hDebtTok.2.1 addrs.poolId,
      hSwPoolIn, h3Eff.1, sacTransferOn_preserves_other_token hTokDiff h2 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hSwPoolOut, h3Other req.colTokenId hTokDiff.symm hColTok.1 addrs.poolId,
      h2Eff.2.2 addrs.poolId (dist_UP hDist).symm (dist_PC hDist),
      requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.debtTokenId hTokDiff hDebtTok.1 hDebtTok.2.1 addrs.swapAggregatorId,
      hSwIn, h3Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl,
      sacTransferOn_preserves_other_token hTokDiff h2 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSwOut, h3Other req.colTokenId hTokDiff.symm hColTok.1 addrs.swapAggregatorId,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm hSwNeCtrl,
      requireAuth_preserves_sacBal h1]

private theorem repayWithCollateralFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : RepayWithCollateralRequest}
    {aOut : AccountPositionState} {swapFee excess : Int}
    (hDist : addrs.Distinct) (hColTok : TokenDisjointFromContracts addrs req.colTokenId)
    (hDebtTok : TokenDisjointFromContracts addrs req.debtTokenId)
    (hFlow : repayWithCollateralFlow addrs (.contract addrs.userId) env req = ok ((aOut, swapFee, excess), next)) :
    0 < req.colAmount ∧ req.colAmount ≤ req.account.collateral ∧ req.colAmount ≤ req.colMarket.cash ∧
    0 < req.swappedDebtOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.colAmount ∧
    sacBalOf req.colTokenId next.state.store addrs.poolId =
      sacBalOf req.colTokenId env.state.store addrs.poolId - req.colAmount ∧
    sacBalOf req.debtTokenId next.state.store addrs.poolId =
      sacBalOf req.debtTokenId env.state.store addrs.poolId + min req.swappedDebtOut req.account.debt ∧
    sacBalOf req.colTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.colTokenId env.state.store addrs.swapAggregatorId + (req.colAmount - swapFee) ∧
    sacBalOf req.debtTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.debtTokenId env.state.store addrs.swapAggregatorId - req.swappedDebtOut := by
  unfold repayWithCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hColPos, hColLeA, hColLeCash, _⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, dOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hColTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  obtain ⟨_, hMinPos, hSlip, rfl, hSfNN, hSfLe, _, _, _, _, _⟩ := swapLeg_spec hDist hColTok hDebtTok hTokDiff hSw
  obtain ⟨hSwIn, hSwOut, hSwPoolIn, hSwPoolOut⟩ := swapLeg_pool_and_router_bals hDist hColTok hDebtTok hTokDiff hSw
  obtain ⟨hLegPool, hLegSw⟩ := repayPoolCommitLeg_pool_and_router_bals hDist hDebtTok (by omega) hLeg
  obtain ⟨_, hLegOther, _, _, _, _⟩ := repayPoolCommitLeg_spec hDist hDebtTok hLeg
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  refine ⟨hColPos, hColLeA, hColLeCash, by omega, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.colTokenId hTokDiff hColTok.1 hColTok.2.1 addrs.poolId,
      hSwPoolIn, h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hSwPoolOut, h2Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.colTokenId hTokDiff hColTok.1 hColTok.2.1 addrs.swapAggregatorId,
      hSwIn, h2Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSwOut, h2Other req.debtTokenId hTokDiff.symm hDebtTok.1 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]

private theorem swapCollateralFlow_pool_and_router_bals {addrs : ProtocolAddrs} {caller : StellarAsset.Address}
    {env next : EnvState} {req : SwapCollateralRequest}
    {aOut : AccountPositionState} {swapFee newColOut : Int}
    (hDist : addrs.Distinct) (hOldTok : TokenDisjointFromContracts addrs req.oldColTokenId)
    (hNewTok : TokenDisjointFromContracts addrs req.newColTokenId)
    (hFlow : swapCollateralFlow addrs caller env req = ok ((aOut, swapFee, newColOut), next)) :
    0 < req.fromAmount ∧ req.fromAmount ≤ req.account.collateral ∧ req.fromAmount ≤ req.oldColMarket.cash ∧
    0 < req.swappedNewColOut ∧ 0 ≤ swapFee ∧ swapFee ≤ req.fromAmount ∧
    newColOut = req.swappedNewColOut ∧
    sacBalOf req.oldColTokenId next.state.store addrs.poolId =
      sacBalOf req.oldColTokenId env.state.store addrs.poolId - req.fromAmount ∧
    sacBalOf req.newColTokenId next.state.store addrs.poolId =
      sacBalOf req.newColTokenId env.state.store addrs.poolId + req.swappedNewColOut ∧
    sacBalOf req.oldColTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.oldColTokenId env.state.store addrs.swapAggregatorId + (req.fromAmount - swapFee) ∧
    sacBalOf req.newColTokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.newColTokenId env.state.store addrs.swapAggregatorId - req.swappedNewColOut := by
  unfold swapCollateralFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hFromPos, hFromLeA, hFromLeCash⟩ := of_decide_eq_true (requireCond_eq_ok hC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, nOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e8, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hOldTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  obtain ⟨_, hMinPos, hSlip, rfl, hSfNN, hSfLe, _, _, _, _, _⟩ := swapLeg_spec hDist hOldTok hNewTok hTokDiff hSw
  obtain ⟨hSwIn, hSwOut, hSwPoolIn, hSwPoolOut⟩ := swapLeg_pool_and_router_bals hDist hOldTok hNewTok hTokDiff hSw
  obtain ⟨hLegPool, hLegSw⟩ := supplyToPoolCommitLeg_pool_and_router_bals hDist hNewTok hLeg
  obtain ⟨_, hLegOther, _, _, _, _⟩ := supplyToPoolCommitLeg_spec hDist hNewTok hLeg
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  refine ⟨hFromPos, hFromLeA, hFromLeCash, by omega, hSfNN, hSfLe, rfl, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.oldColTokenId hTokDiff hOldTok.1 hOldTok.2.1 addrs.poolId,
      hSwPoolIn, h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hSwPoolOut, h2Other req.newColTokenId hTokDiff.symm hNewTok.1 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.oldColTokenId hTokDiff hOldTok.1 hOldTok.2.1 addrs.swapAggregatorId,
      hSwIn, h2Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSwOut, h2Other req.newColTokenId hTokDiff.symm hNewTok.1 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]

private theorem swapDebtFlow_pool_and_router_bals {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SwapDebtRequest}
    {aOut : AccountPositionState} {swapFee excess : Int}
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
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hC1, hFlow⟩ := result_bind_ok hFlow
  have ⟨hTokDiff, hNewPos, hFeeNN, hFeeLt, _⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟩, hC2, hFlow⟩ := result_bind_ok hFlow
  have hLeCash := of_decide_eq_true (requireCond_eq_ok hC2)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟨sf, oOut⟩, e4⟩, hSw, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e9, hLeg, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, h2Other, _, _⟩ := invokeTransferWriteEmit_spec hNewTok.1 h2
  have h2Eff := h2Diff (dist_PC hDist)
  obtain ⟨_, hMinPos, hSlip, rfl, hSfNN, hSfLe, _, _, _, _, _⟩ := swapLeg_spec hDist hNewTok hOldTok hTokDiff.symm hSw
  obtain ⟨hSwIn, hSwOut, hSwPoolIn, hSwPoolOut⟩ := swapLeg_pool_and_router_bals hDist hNewTok hOldTok hTokDiff.symm hSw
  obtain ⟨hLegPool, hLegSw⟩ := repayPoolCommitLeg_pool_and_router_bals hDist hOldTok (by omega) hLeg
  obtain ⟨_, hLegOther, _, _, _, _⟩ := repayPoolCommitLeg_spec hDist hOldTok hLeg
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  refine ⟨hNewPos, hFeeNN, hFeeLt, hLeCash, by omega, hSfNN, hSfLe, ?_, ?_, ?_, ?_⟩
  · rw [hLegOther req.newDebtTokenId hTokDiff.symm hNewTok.1 hNewTok.2.1 addrs.poolId,
      hSwPoolIn, h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hLegPool, hSwPoolOut, h2Other req.oldDebtTokenId hTokDiff hOldTok.1 addrs.poolId,
      requireAuth_preserves_sacBal h1]
  · rw [hLegOther req.newDebtTokenId hTokDiff.symm hNewTok.1 hNewTok.2.1 addrs.swapAggregatorId,
      hSwIn, h2Eff.2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl, requireAuth_preserves_sacBal h1]
  · rw [hLegSw, hSwOut, h2Other req.oldDebtTokenId hTokDiff hOldTok.1 addrs.swapAggregatorId,
      requireAuth_preserves_sacBal h1]

private theorem defindexDeposit_pool_ctrl_router {addrs : ProtocolAddrs}
    {env next : EnvState} {req : DeFindexDepositRequest}
    {mOut : PoolMarketState} {aOut : AccountPositionState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hFlow : defindexDepositFlow addrs (.contract addrs.userId) env req = ok ((mOut, aOut), next)) :
    sacBalOf req.tokenId next.state.store addrs.controllerId =
      sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenId env.state.store addrs.swapAggregatorId := by
  unfold defindexDepositFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hRet
  have h2Eff := (sacTransferOn_balance_effect h2).2.2 (dist_UD hDist)
  obtain ⟨_, _, _, h3Diff, _, _, _, _⟩ := invokeTransferWriteEmit_spec hTok.2.2.2 h3
  have h3Eff := h3Diff (dist_DP hDist)
  obtain ⟨_, _, h4Tok, _⟩ := invokeWriteEmit_spec h4
  refine ⟨?_, ?_⟩
  · rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.controllerId,
      h4Tok req.tokenId hTok.1 addrs.controllerId,
      h3Eff.2.2 addrs.controllerId (dist_DC hDist).symm (dist_PC hDist).symm,
      h2Eff.2.2 addrs.controllerId (dist_UC hDist).symm (dist_DC hDist).symm,
      requireAuth_preserves_sacBal h1]
  · rw [storageSetOn_preserves_sacBal hTok.2.1.symm h5 addrs.swapAggregatorId,
      h4Tok req.tokenId hTok.1 addrs.swapAggregatorId,
      h3Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.2.2.1.2 (dist_pairs hDist).2.1.2.1.symm,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).1.2.2.1.symm (dist_pairs hDist).2.2.2.1.2,
      requireAuth_preserves_sacBal h1]

private theorem defindexWithdrawBounded_pool_ctrl_router {addrs : ProtocolAddrs}
    {vault : StellarAsset.Address} {env next : EnvState} {req : DeFindexBoundedWithdrawRequest}
    {mOut : PoolMarketState} {aOut : AccountPositionState} {isFull : Bool} {actualPaid : Int}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs req.tokenId)
    (hRecP : req.recipient ≠ addrs.poolId) (hRecC : req.recipient ≠ addrs.controllerId)
    (hRecS : req.recipient ≠ addrs.swapAggregatorId)
    (hFlow : defindexWithdrawBoundedFlow addrs vault env req =
      ok ((mOut, aOut, isFull, actualPaid), next)) :
    0 < actualPaid ∧ actualPaid ≤ req.account.collateral ∧ actualPaid ≤ req.market.cash ∧
    mOut = { req.market with cash := req.market.cash - actualPaid, totalSupplied := req.market.totalSupplied - actualPaid } ∧
    aOut = { req.account with collateral := req.account.collateral - actualPaid } ∧
    sacBalOf req.tokenId next.state.store addrs.poolId =
      sacBalOf req.tokenId env.state.store addrs.poolId - actualPaid ∧
    sacBalOf req.tokenId next.state.store addrs.controllerId =
      sacBalOf req.tokenId env.state.store addrs.controllerId ∧
    sacBalOf req.tokenId next.state.store addrs.swapAggregatorId =
      sacBalOf req.tokenId env.state.store addrs.swapAggregatorId ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ ⟨req.tokenId, .persistent, SacContractBalance.key owner⟩) →
      slot ≠ ⟨addrs.poolId, .persistent, poolMarketCodec.encodeKey ⟨req.hubId, req.tokenId⟩⟩ →
      slot.contract ≠ addrs.defindexId →
      slot ≠ ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey req.accountId⟩ →
      next.state.store slot = env.state.store slot) := by
  unfold defindexWithdrawBoundedFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, hAmtC, hFlow⟩ := result_bind_ok hFlow
  have ⟨hPaidPos, hLeCol, hLeCash, _⟩ := of_decide_eq_true (requireCond_eq_ok hAmtC)
  obtain ⟨e2, h2, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e3, h3, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
  obtain ⟨e5, h5, hRet⟩ := result_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨⟨rfl, rfl, rfl, rfl⟩, rfl⟩ := hRet
  obtain ⟨_, _, _, h2Diff, _, _, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  have h2Eff := h2Diff hRecP.symm
  obtain ⟨e5', h5Eq, _, h5Store, _⟩ :=
    emitEventOn_spec e4 addrs.defindexId [.symbol "defindex_withdraw".toUTF8]
      (StellarAsset.intValue (if decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
        then unscaleSupplyFloor req.principal req.supplyIndex req.decScale else req.requestedAmount))
  rw [h5Eq] at h5; simp only [ok.injEq] at h5; subst e5'
  have hTail : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok e5.state.store p = sacBalOf tok e2.state.store p := by
    intro tok hT p
    have hE4 : sacBalOf tok e4.state.store p = sacBalOf tok e3.state.store p := by
      by_cases hF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
      · simp only [hF, ↓reduceIte] at h4
        exact storageRemoveOn_preserves_sacBal hT.2.2.2.symm h4 p
      · have hFF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = false :=
          Bool.eq_false_iff.mpr hF
        simp only [hFF, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4; rfl
    rw [h5Store, hE4, storageSetOn_preserves_sacBal hT.2.1.symm h3 p]
  refine ⟨hPaidPos, hLeCol, hLeCash, rfl, rfl, ?_, ?_, ?_, fun slot hNT hNonSac hNonPool hNonDefx hNonCtrl => ?_⟩
  · rw [hTail req.tokenId hTok addrs.poolId, h2Eff.1, requireAuth_preserves_sacBal h1]
  · rw [hTail req.tokenId hTok addrs.controllerId,
      h2Eff.2.2 addrs.controllerId (dist_PC hDist).symm hRecC.symm,
      requireAuth_preserves_sacBal h1]
  · rw [hTail req.tokenId hTok addrs.swapAggregatorId,
      h2Eff.2.2 addrs.swapAggregatorId (dist_pairs hDist).2.1.2.1.symm hRecS.symm,
      requireAuth_preserves_sacBal h1]
  · have hE4Slot : e4.state.store slot = e3.state.store slot := by
      by_cases hF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale)
      · simp only [hF, ↓reduceIte] at h4
        exact storageRemoveOn_preserves_other_slots h4 _ (fun h => hNonDefx (congrArg Storage.Slot.contract h))
      · have hFF : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = false :=
          Bool.eq_false_iff.mpr hF
        simp only [hFF, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h4; subst h4; rfl
    rw [h5Store, hE4Slot,
      storageSetOn_preserves_other_slots h3 _ hNonCtrl,
      h2Slot slot hNT hNonSac hNonPool,
      HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

private theorem swapAggregatorReserve_other_bals_and_slots {addrs : ProtocolAddrs}
    {env next : EnvState} {req : SwapRequest} {staticFee refFee payout : Int}
    (hDist : addrs.Distinct)
    (hTokIn : TokenDisjointFromContracts addrs req.tokenIn)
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
  obtain ⟨⟨⟩, _, hExec⟩ := result_bind_ok hFlow
  obtain ⟨⟨ret, mid⟩, hInv, hRet⟩ := result_bind_ok hExec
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
    have hResB : sacBalOf tok sRes.store p = sacBalOf tok sRef.store p :=
      (swapCondStorageSet_preserves_sacBal hT.2.2.1 hRes).1 p
    have hRefB : sacBalOf tok sRef.store p = sacBalOf tok sAdmin.store p :=
      (swapCondStorageSet_preserves_sacBal hT.2.2.1 hRef).1 p
    have hAdminB : sacBalOf tok sAdmin.store p = sacBalOf tok sHopOut.store p :=
      (swapCondStorageSet_preserves_sacBal hT.2.2.1 hAdmin).1 p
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
    rw [hPayB, hResB, hRefB, hAdminB, hHopOutB, hHopInB, hPullB]
    exact sacBalOf_eq_of_slot_eq (hAuthSlot _ (by simp))
  refine ⟨fun tok hT => ⟨?_, ?_⟩, fun aid => ?_⟩
  · dsimp only [LedgerState.popAuthFrame]
    exact hBalPres addrs.poolId hTrPool.symm hRecPool.symm hVenPool.symm hSwNePool.symm tok hT
  · dsimp only [LedgerState.popAuthFrame]
    exact hBalPres addrs.controllerId hTrCtrl.symm hRecCtrl.symm hVenCtrl.symm hSwNeCtrl.symm tok hT
  · dsimp only [LedgerState.popAuthFrame]
    have hPayS := nestedSacTransfer_preserves_non_sac_slots hPay ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (by simp) (fun _ h => hTokOut.2.1 (congrArg Storage.Slot.contract h).symm)
    have hResS := (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRes).2
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (fun h => hSwNeCtrl (congrArg Storage.Slot.contract h).symm)
    have hRefS := (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hRef).2
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (fun h => hSwNeCtrl (congrArg Storage.Slot.contract h).symm)
    have hAdminS := (swapCondStorageSet_preserves_sacBal hTokOut.2.2.1 hAdmin).2
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (fun h => hSwNeCtrl (congrArg Storage.Slot.contract h).symm)
    have hHopOutS := nestedSacTransfer_preserves_non_sac_slots hHopOut ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (by simp) (fun _ h => hTokOut.2.1 (congrArg Storage.Slot.contract h).symm)
    have hHopInS := nestedSacTransfer_preserves_non_sac_slots hHopIn ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (by simp) (fun _ h => hTokIn.2.1 (congrArg Storage.Slot.contract h).symm)
    have hPullS := nestedSacTransfer_preserves_non_sac_slots hPull ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩
      (by simp) (fun _ h => hTokIn.2.1 (congrArg Storage.Slot.contract h).symm)
    rw [hPayS, hResS, hRefS, hAdminS, hHopOutS, hHopInS, hPullS]
    exact hAuthSlot _ (by simp)

private theorem migrateDebtLegStep_pool_router_acct {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendDebtLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (_hTokNeBlend : leg.tokenId ≠ blendPoolId) (hBlNeSw : blendPoolId ≠ addrs.swapAggregatorId)
    (hStep : migrateDebtLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.cap ∧ 0 ≤ leg.repayActual ∧ leg.repayActual ≤ leg.cap ∧ leg.cap ≤ leg.market.cash ∧
    mOut = { leg.market with cash := leg.market.cash - leg.repayActual, totalBorrowed := leg.market.totalBorrowed + leg.repayActual } ∧
    sacBalOf leg.tokenId next.state.store addrs.poolId =
      sacBalOf leg.tokenId env.state.store addrs.poolId - leg.repayActual ∧
    (∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok next.state.store addrs.poolId = sacBalOf tok env.state.store addrs.poolId) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  unfold migrateDebtLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hCapPos, hRepNN, hRepLe, hCapCash, hBlPool, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨e2, h2, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, _, hStep⟩ := result_bind_ok hStep
  have hPoolNeCtrl := dist_PC hDist
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  obtain ⟨_, _, _, h2Eff, _, h2Other, h2Slot, _⟩ := invokeTransferWriteEmit_spec hTok.1 h2
  obtain ⟨fgOpt, eG1, eG2, _, _, hGSet, hGAct, hGRem⟩ := withFlashGuard_ok_elim hGuard
  obtain ⟨eGrant, hGrant, hAct2⟩ := result_bind_ok hGAct
  obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hAct2
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨_, hGrantStore, _⟩ := addInvokerTransferGrant_ok hGrant
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl.symm
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eG1.state.store p = sacBalOf tok e2.state.store p :=
    fun tok hT p => storageSetOn_preserves_sacBal hT.2.1.symm hGSet p
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => storageRemoveOn_preserves_sacBal hT.2.1.symm hGRem p
  have hAfterCtrlDebt : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.cap - leg.repayActual := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.1]
    rw [show sacBalOf leg.tokenId eGrant.state.store addrs.controllerId =
        sacBalOf leg.tokenId eG1.state.store addrs.controllerId by simp [sacBalOf, hGrantStore],
      hCtrlG1 leg.tokenId hTok addrs.controllerId, (h2Eff hPoolNeCtrl).2.1]
  have hAfterPoolDebt : sacBalOf leg.tokenId eAfter.state.store addrs.poolId =
      sacBalOf leg.tokenId env.state.store addrs.poolId - leg.cap := by
    rw [hCtrlAfter leg.tokenId hTok addrs.poolId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.2 addrs.poolId hPoolNeCtrl hBlPool.symm]
    rw [show sacBalOf leg.tokenId eGrant.state.store addrs.poolId =
        sacBalOf leg.tokenId eG1.state.store addrs.poolId by simp [sacBalOf, hGrantStore],
      hCtrlG1 leg.tokenId hTok addrs.poolId, (h2Eff hPoolNeCtrl).1]
  have hAfterOther : ∀ tok p, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store p = sacBalOf tok env.state.store p := by
    intro tok p hT hNe
    rw [hCtrlAfter tok hT p, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr p]; dsimp only [LedgerState.pushAuthFrame]
    rw [show sacBalOf tok eGrant.state.store p = sacBalOf tok eG1.state.store p by simp [sacBalOf, hGrantStore],
      hCtrlG1 tok hT p, h2Other tok hNe hT.1 p]
  have hAfterSw : ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok eAfter.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId := by
    intro tok hT
    by_cases hEq : tok = leg.tokenId
    · subst hEq
      rw [hCtrlAfter leg.tokenId hTok addrs.swapAggregatorId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
      rw [hSubEff.2.2 addrs.swapAggregatorId hSwNeCtrl hBlNeSw.symm]
      rw [show sacBalOf leg.tokenId eGrant.state.store addrs.swapAggregatorId =
          sacBalOf leg.tokenId eG1.state.store addrs.swapAggregatorId by simp [sacBalOf, hGrantStore],
        hCtrlG1 leg.tokenId hTok addrs.swapAggregatorId,
        (h2Eff hPoolNeCtrl).2.2 addrs.swapAggregatorId hSwNePool hSwNeCtrl]
    · exact hAfterOther tok addrs.swapAggregatorId hT hEq
  have hAfterCtrlOther : ∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId := by
    intro tok hT hNe
    rw [hCtrlAfter tok hT addrs.controllerId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr addrs.controllerId]; dsimp only [LedgerState.pushAuthFrame]
    rw [show sacBalOf tok eGrant.state.store addrs.controllerId =
        sacBalOf tok eG1.state.store addrs.controllerId by simp [sacBalOf, hGrantStore],
      hCtrlG1 tok hT addrs.controllerId, h2Other tok hNe hT.1 addrs.controllerId]
  have hAfterAcct : ∀ aid, eAfter.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ := by
    intro aid
    have hRemNe : (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ := by
      intro h; injection h with _ _ hk; simp [controllerAccountCodec, flashGuardCodec] at hk
    have hSubS := nestedSacTransfer_preserves_non_sac_slots hSubTr
      ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ (by simp)
      (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
    rw [storageRemoveOn_preserves_other_slots hGRem _ hRemNe, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubS]; dsimp only [LedgerState.pushAuthFrame]
    rw [show eGrant.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
        eG1.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ by rw [hGrantStore],
      storageSetOn_preserves_other_slots hGSet _ hRemNe]
    exact h2Slot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
      (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h))
  by_cases hRefPos : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
      sacBalOf leg.tokenId env.state.store addrs.controllerId > 0
  · simp only [hRefPos, ↓reduceIte] at hStep
    obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep
    obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
    have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
    obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
    have hRefEq : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
        sacBalOf leg.tokenId env.state.store addrs.controllerId = leg.cap - leg.repayActual := by
      rw [hAfterCtrlDebt]; omega
    refine ⟨hCapPos, hRepNN, hRepLe, hCapCash, by congr 1 <;> omega, ?_, ?_, ?_, ?_, ?_⟩
    · rw [h4Tok leg.tokenId hTok.1 addrs.poolId, h3Eff.2.1, hAfterPoolDebt]; omega
    · intro tok hT hNe
      rw [h4Tok tok hT.1 addrs.poolId, sacTransferOn_preserves_other_token hNe h3 addrs.poolId]
      exact hAfterOther tok addrs.poolId hT hNe
    · intro tok hT
      rw [h4Tok tok hT.1 addrs.swapAggregatorId]
      by_cases hEq : tok = leg.tokenId
      · subst hEq
        rw [h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool, hAfterSw leg.tokenId hTok]
      · rw [sacTransferOn_preserves_other_token hEq h3 addrs.swapAggregatorId, hAfterSw tok hT]
    · intro tok hT
      rw [h4Tok tok hT.1 addrs.controllerId]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [h3Eff.1, hAfterCtrlDebt]; omega
      · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId, hAfterCtrlOther tok hT hEq]
    · intro aid
      rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
        sacTransferOn_preserves_non_sac_slots h3 _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm),
        hAfterAcct aid]
  · simp only [hRefPos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at hStep
    obtain ⟨rfl, rfl⟩ := hStep
    have hFull : leg.repayActual = leg.cap := by rw [hAfterCtrlDebt] at hRefPos; omega
    refine ⟨hCapPos, hRepNN, hRepLe, hCapCash, by congr 1 <;> omega, ?_, ?_, hAfterSw, ?_, hAfterAcct⟩
    · rw [hAfterPoolDebt, hFull]
    · intro tok hT hNe
      exact hAfterOther tok addrs.poolId hT hNe
    · intro tok hT
      by_cases hEq : tok = leg.tokenId
      · subst hEq; rw [hAfterCtrlDebt, hFull]; omega
      · exact hAfterCtrlOther tok hT hEq

private theorem migrateWithdrawLegStep_pool_router_acct {addrs : ProtocolAddrs} {blendPoolId : Auth.ContractId}
    {hubId : Nat} {env next : EnvState} {leg : BlendWithdrawLeg} {mOut : PoolMarketState}
    (hDist : addrs.Distinct) (hTok : TokenDisjointFromContracts addrs leg.tokenId)
    (_hTokNeBlend : leg.tokenId ≠ blendPoolId) (hBlNeSw : blendPoolId ≠ addrs.swapAggregatorId)
    (hStep : migrateWithdrawLegStep addrs blendPoolId hubId env leg = ok (mOut, next)) :
    0 < leg.sweptAmount ∧ leg.minDeposit ≤ leg.sweptAmount ∧
    mOut = { leg.market with cash := leg.market.cash + leg.sweptAmount, totalSupplied := leg.market.totalSupplied + leg.sweptAmount } ∧
    sacBalOf leg.tokenId next.state.store addrs.poolId =
      sacBalOf leg.tokenId env.state.store addrs.poolId + leg.sweptAmount ∧
    (∀ tok, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok next.state.store addrs.poolId = sacBalOf tok env.state.store addrs.poolId) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId) ∧
    (∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok next.state.store addrs.controllerId = sacBalOf tok env.state.store addrs.controllerId) ∧
    (∀ aid, next.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ =
      env.state.store ⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩) := by
  unfold migrateWithdrawLegStep at hStep
  obtain ⟨⟨⟩, hC1, hStep⟩ := result_bind_ok hStep
  have ⟨hSwPos, hMinLe, hBlPool, hBlCtrl⟩ := of_decide_eq_true (requireCond_eq_ok hC1)
  obtain ⟨⟨⟨⟩, eAfter⟩, hGuard, hStep⟩ := result_bind_ok hStep
  obtain ⟨⟨⟩, _, hStep⟩ := result_bind_ok hStep
  obtain ⟨e3, h3, hStep⟩ := result_bind_ok hStep
  obtain ⟨e4, h4, hRet⟩ := result_bind_ok hStep
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨_, eG1, eG2, _, _, hGSet, hGAct, hGRem⟩ := withFlashGuard_ok_elim hGuard
  obtain ⟨res, hSub, hRetG⟩ := result_bind_ok hGAct
  simp only [ok.injEq, Prod.mk.injEq] at hRetG; obtain ⟨_, rfl⟩ := hRetG
  obtain ⟨childSt, _, hSubRun, hSubSt⟩ := HostBridge.invokeContract_elim hSub
  obtain ⟨⟨⟩, stSub, hSubTr, hSubPure⟩ := exceptState_bind_ok hSubRun
  dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hSubPure
  have hChEq : stSub = childSt := (Prod.mk.inj hSubPure).2; subst hChEq
  have hSubEff := (nestedSacTransfer_balance_effect hSubTr).2.2 hBlCtrl
  dsimp only [LedgerState.pushAuthFrame] at hSubEff
  have hPoolNeCtrl := dist_PC hDist
  have hSwNePool := (dist_pairs hDist).2.1.2.1.symm
  have hSwNeCtrl := (dist_CSw hDist).symm
  have hCtrlG1 : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eG1.state.store p = sacBalOf tok env.state.store p :=
    fun tok hT p => storageSetOn_preserves_sacBal hT.2.1.symm hGSet p
  have hCtrlAfter : ∀ tok, TokenDisjointFromContracts addrs tok → ∀ p,
      sacBalOf tok eAfter.state.store p = sacBalOf tok res.2.state.store p :=
    fun tok hT p => storageRemoveOn_preserves_sacBal hT.2.1.symm hGRem p
  have hAfterCtrlSw : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId =
      sacBalOf leg.tokenId env.state.store addrs.controllerId + leg.sweptAmount := by
    rw [hCtrlAfter leg.tokenId hTok addrs.controllerId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.1, hCtrlG1 leg.tokenId hTok addrs.controllerId]
  have hAfterPoolSw : sacBalOf leg.tokenId eAfter.state.store addrs.poolId =
      sacBalOf leg.tokenId env.state.store addrs.poolId := by
    rw [hCtrlAfter leg.tokenId hTok addrs.poolId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [hSubEff.2.2 addrs.poolId hBlPool.symm hPoolNeCtrl, hCtrlG1 leg.tokenId hTok addrs.poolId]
  have hAfterOther : ∀ tok p, TokenDisjointFromContracts addrs tok → tok ≠ leg.tokenId →
      sacBalOf tok eAfter.state.store p = sacBalOf tok env.state.store p := by
    intro tok p hT hNe
    rw [hCtrlAfter tok hT p, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_other_token hNe hSubTr p]
    exact hCtrlG1 tok hT p
  have hAfterSw : ∀ tok, TokenDisjointFromContracts addrs tok →
      sacBalOf tok eAfter.state.store addrs.swapAggregatorId = sacBalOf tok env.state.store addrs.swapAggregatorId := by
    intro tok hT
    by_cases hEq : tok = leg.tokenId
    · subst hEq
      rw [hCtrlAfter leg.tokenId hTok addrs.swapAggregatorId, hSubSt]; dsimp only [LedgerState.popAuthFrame]
      rw [hSubEff.2.2 addrs.swapAggregatorId hBlNeSw.symm hSwNeCtrl, hCtrlG1 leg.tokenId hTok addrs.swapAggregatorId]
    · exact hAfterOther tok addrs.swapAggregatorId hT hEq
  have h3Eff := (sacTransferOn_balance_effect h3).2.2 hPoolNeCtrl.symm
  obtain ⟨_, h4Slot, h4Tok, _⟩ := invokeWriteEmit_spec h4
  have hDepEq : sacBalOf leg.tokenId eAfter.state.store addrs.controllerId -
      sacBalOf leg.tokenId env.state.store addrs.controllerId = leg.sweptAmount := by
    rw [hAfterCtrlSw]; omega
  refine ⟨hSwPos, hMinLe, by congr 1 <;> omega, ?_, ?_, ?_, ?_, ?_⟩
  · rw [h4Tok leg.tokenId hTok.1 addrs.poolId, h3Eff.2.1, hAfterPoolSw]; omega
  · intro tok hT hNe
    rw [h4Tok tok hT.1 addrs.poolId, sacTransferOn_preserves_other_token hNe h3 addrs.poolId,
      hAfterOther tok addrs.poolId hT hNe]
  · intro tok hT
    rw [h4Tok tok hT.1 addrs.swapAggregatorId]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [h3Eff.2.2 addrs.swapAggregatorId hSwNeCtrl hSwNePool, hAfterSw leg.tokenId hTok]
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.swapAggregatorId, hAfterSw tok hT]
  · intro tok hT
    rw [h4Tok tok hT.1 addrs.controllerId]
    by_cases hEq : tok = leg.tokenId
    · subst hEq; rw [h3Eff.1, hAfterCtrlSw]; omega
    · rw [sacTransferOn_preserves_other_token hEq h3 addrs.controllerId,
        hAfterOther tok addrs.controllerId hT hEq]
  · intro aid
    have hRemNe : (⟨addrs.controllerId, .persistent, controllerAccountCodec.encodeKey aid⟩ :
        Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨addrs.controllerId, .persistent, flashGuardCodec.encodeKey ()⟩ := by
      intro h; injection h with _ _ hk; simp [controllerAccountCodec, flashGuardCodec] at hk
    rw [h4Slot _ (fun h => hPoolNeCtrl.symm (congrArg Storage.Slot.contract h)),
      sacTransferOn_preserves_non_sac_slots h3 _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm),
      storageRemoveOn_preserves_other_slots hGRem _ hRemNe, hSubSt]; dsimp only [LedgerState.popAuthFrame]
    rw [nestedSacTransfer_preserves_non_sac_slots hSubTr _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)]
    dsimp only [LedgerState.pushAuthFrame]
    exact storageSetOn_preserves_other_slots hGSet _ hRemNe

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
    simp only [migrateDebtLegs, ok.injEq, Prod.mk.injEq] at hRun
    obtain ⟨rfl, rfl⟩ := hRun
    exact ⟨fun _ h => absurd h (by simp), fun tok hT => ⟨rfl, hMktInv tok hT⟩,
      fun _ _ => rfl, fun _ _ => rfl, fun _ _ => rfl, fun _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateDebtLegs at hRun
    obtain ⟨⟨m1, e1⟩, hStep, hRest0⟩ := result_bind_ok hRun
    obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hRest0
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegOk := hLegsOk leg (by simp)
    have hLegTok := hTokDisj leg.tokenId hLegOk.1
    simp only [List.map_cons, List.nodup_cons] at hUniq
    obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    obtain ⟨hCapPos, hRepNN, hRepLe, hCapCash, rfl, hP1, hPOth, hSw1, hCtrl1, hAcct1⟩ :=
      migrateDebtLegStep_pool_router_acct hDist hLegTok hLegOk.2.1 hBlNeSw hStep
    let m1 : PoolMarketState := { leg.market with
      cash := leg.market.cash - leg.repayActual
      totalBorrowed := leg.market.totalBorrowed + leg.repayActual }
    have hMkt1Inv : ∀ tok ∈ tokens,
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).cash ∧
        (updateFn mktsFn leg.tokenId m1 tok).cash ≤ sacBalOf tok e1.state.store addrs.poolId ∧
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).revenue ∧
        (updateFn mktsFn leg.tokenId m1 tok).totalSupplied + (updateFn mktsFn leg.tokenId m1 tok).revenue ≤
          (updateFn mktsFn leg.tokenId m1 tok).cash + (updateFn mktsFn leg.tokenId m1 tok).totalBorrowed := by
      intro tok hT
      have hOld := hMktInv tok hT
      rw [hLegOk.2.2] at hCapCash
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; dsimp only [m1]; rw [hP1, hLegOk.2.2]; omega
      · simp only [updateFn, hEq, ↓reduceIte]; rw [hPOth tok (hTokDisj tok hT) hEq]; exact hOld
    have hRestOk : ∀ d ∈ rest, d.tokenId ∈ tokens ∧ d.tokenId ≠ blendPoolId ∧
        d.market = updateFn mktsFn leg.tokenId m1 d.tokenId := by
      intro d hd; have hd0 := hLegsOk d (by simp [hd])
      have hNe : d.tokenId ≠ leg.tokenId := fun h => hNotInRest (h ▸ List.mem_map.mpr ⟨d, hd, rfl⟩)
      exact ⟨hd0.1, hd0.2.1, by simp [updateFn, hNe, hd0.2.2]⟩
    have hSw1Inv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok e1.state.store addrs.swapAggregatorId := by
      intro tok hT; rw [hSw1 tok (hTokDisj tok hT)]; exact hSwInv tok hT
    have hIH := ih hNodupRest hRestOk hMkt1Inv hSw1Inv hRest
    dsimp only at hIH ⊢
    have hMkEq : updateMarketsPairs mktsFn (((leg :: rest).map (·.tokenId)).zip mktsOut) =
        updateMarketsPairs (updateFn mktsFn leg.tokenId m1) ((rest.map (·.tokenId)).zip ms) := by
      rw [← hMkts]; rfl
    rw [hMkEq]
    refine ⟨?_, ?_, fun tok hT => (hIH.2.2.1 tok hT).trans (hSw1 tok (hTokDisj tok hT)),
      fun tok hT => (hIH.2.2.2.1 tok hT).trans (hCtrl1 tok (hTokDisj tok hT)), ?_,
      fun aid => (hIH.2.2.2.2.2 aid).trans (hAcct1 aid)⟩
    · intro d hd; simp only [List.mem_cons] at hd
      rcases hd with rfl | hd
      · exact hRepNN
      · exact hIH.1 d hd
    · intro tok hT
      have hS := hIH.2.1 tok hT
      refine ⟨?_, hS.2⟩
      rw [hS.1]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp [updateFn, m1, hLegOk.2.2]
      · simp [updateFn, hEq]
    · intro tok hNotIn
      have hNe : tok ≠ leg.tokenId := fun h => hNotIn (by simp [h])
      have hNotR : tok ∉ rest.map (·.tokenId) := fun h => hNotIn (by simp [h])
      rw [hIH.2.2.2.2.1 tok hNotR]; simp [updateFn, hNe]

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
    simp only [migrateWithdrawLegs, ok.injEq, Prod.mk.injEq] at hRun
    obtain ⟨rfl, rfl⟩ := hRun
    exact ⟨fun _ h => absurd h (by simp), fun tok hT => ⟨rfl, hMktInv tok hT⟩,
      fun _ _ => rfl, fun _ _ => rfl, fun _ => rfl⟩
  | cons leg rest ih =>
    unfold migrateWithdrawLegs at hRun
    obtain ⟨⟨m1, e1⟩, hStep, hRest0⟩ := result_bind_ok hRun
    obtain ⟨⟨ms, e2⟩, hRest, hRet⟩ := result_bind_ok hRest0
    simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨hMkts, rfl⟩ := hRet
    have hLegOk := hLegsOk leg (by simp)
    have hLegTok := hTokDisj leg.tokenId hLegOk.1
    simp only [List.map_cons, List.nodup_cons] at hUniq
    obtain ⟨hNotInRest, hNodupRest⟩ := hUniq
    obtain ⟨hSwPos, _, rfl, hP1, hPOth, hSw1, hCtrl1, hAcct1⟩ :=
      migrateWithdrawLegStep_pool_router_acct hDist hLegTok hLegOk.2.1 hBlNeSw hStep
    let m1 : PoolMarketState := { leg.market with
      cash := leg.market.cash + leg.sweptAmount
      totalSupplied := leg.market.totalSupplied + leg.sweptAmount }
    have hMkt1Inv : ∀ tok ∈ tokens,
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).cash ∧
        (updateFn mktsFn leg.tokenId m1 tok).cash ≤ sacBalOf tok e1.state.store addrs.poolId ∧
        0 ≤ (updateFn mktsFn leg.tokenId m1 tok).revenue ∧
        (updateFn mktsFn leg.tokenId m1 tok).totalSupplied + (updateFn mktsFn leg.tokenId m1 tok).revenue ≤
          (updateFn mktsFn leg.tokenId m1 tok).cash + (updateFn mktsFn leg.tokenId m1 tok).totalBorrowed := by
      intro tok hT
      have hOld := hMktInv tok hT
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; dsimp only [m1]; rw [hP1, hLegOk.2.2]; omega
      · simp only [updateFn, hEq, ↓reduceIte]; rw [hPOth tok (hTokDisj tok hT) hEq]; exact hOld
    have hRestOk : ∀ w ∈ rest, w.tokenId ∈ tokens ∧ w.tokenId ≠ blendPoolId ∧
        w.market = updateFn mktsFn leg.tokenId m1 w.tokenId := by
      intro w hw; have hw0 := hLegsOk w (by simp [hw])
      have hNe : w.tokenId ≠ leg.tokenId := fun h => hNotInRest (h ▸ List.mem_map.mpr ⟨w, hw, rfl⟩)
      exact ⟨hw0.1, hw0.2.1, by simp [updateFn, hNe, hw0.2.2]⟩
    have hSw1Inv : ∀ tok ∈ tokens, 0 ≤ resFn tok ∧ resFn tok ≤ sacBalOf tok e1.state.store addrs.swapAggregatorId := by
      intro tok hT; rw [hSw1 tok (hTokDisj tok hT)]; exact hSwInv tok hT
    have hIH := ih hNodupRest hRestOk hMkt1Inv hSw1Inv hRest
    dsimp only at hIH ⊢
    have hMkEq : updateMarketsPairs mktsFn (((leg :: rest).map (·.tokenId)).zip mktsOut) =
        updateMarketsPairs (updateFn mktsFn leg.tokenId m1) ((rest.map (·.tokenId)).zip ms) := by
      rw [← hMkts]; rfl
    rw [hMkEq]
    refine ⟨?_, ?_, fun tok hT => (hIH.2.2.1 tok hT).trans (hSw1 tok (hTokDisj tok hT)),
      fun tok hT => (hIH.2.2.2.1 tok hT).trans (hCtrl1 tok (hTokDisj tok hT)),
      fun aid => (hIH.2.2.2.2 aid).trans (hAcct1 aid)⟩
    · intro w hw; simp only [List.mem_cons] at hw
      rcases hw with rfl | hw
      · exact hSwPos
      · exact hIH.1 w hw
    · intro tok hT
      have hS := hIH.2.1 tok hT
      refine ⟨?_, hS.2⟩
      rw [hS.1]
      by_cases hEq : tok = leg.tokenId
      · subst hEq; simp [updateFn, m1, hLegOk.2.2]
      · simp [updateFn, hEq]

/-- Single-step preservation of `GlobalSolvencyInv`, revenue monotonicity, router & controller reserve
non-drain, and untouched account isolation across all 15 protocol steps. -/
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
  rcases hInv with ⟨hDist, hTokNodup, hTokDisj, hMktInv, hSwInv, hCtrlInv, hAcctInv⟩
  cases s with
  | supply req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, _, _, _, hPool, hCtrl, hSlot, _⟩ :=
      controllerSupplyFlow_conservation_and_isolation st.addrs st.env nextEnv req _ _ hDist hTok hFlow
    have hMA : mOut = { req.market with
        cash := req.market.cash + req.amount
        totalSupplied := req.market.totalSupplied + req.amount } ∧
        aOut = { req.account with collateral := req.account.collateral + req.amount } := by
      unfold controllerSupplyFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.symm⟩
    rw [hMA.1, hMA.2]
    have hSwSame := controllerSupply_router_bal hDist hTok hFlow
    have hOldM := hMktInv req.tokenId hIn; rw [← hMktEq] at hOldM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPool]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hS := hMktInv tok hT
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hS
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSwSame]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrl]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | borrow caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, hRec5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, hLeCash, _, _, hSlot, _⟩ :=
      controllerBorrowFlow_conservation_and_isolation st.addrs caller st.env nextEnv req _ _ hDist hTok hRec5 hFlow
    obtain ⟨hPool, hCtrl, hSw⟩ := poolOutController_bals hDist hTok hRecP hRecC hRecS hFlow
    unfold controllerBorrowFlow at hFlow
    have hMOut : mOut = { req.market with cash := req.market.cash - req.amount, totalBorrowed := req.market.totalBorrowed + req.amount } :=
      (poolOutControllerFlow_spec hDist hTok hRec5 hFlow).2.1
    have hAOut : aOut = { req.account with debt := req.account.debt + req.amount } :=
      (poolOutControllerFlow_spec hDist hTok hRec5 hFlow).2.2.1
    subst hMOut; subst hAOut
    have hOldM := hMktInv req.tokenId hIn; rw [← hMktEq] at hOldM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPool]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSw]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrl]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; exact ⟨hOldA.1, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | withdraw caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, hRec5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, hLeCol, hLeCash, _, _, hSlot, _⟩ :=
      controllerWithdrawFlow_conservation_and_isolation st.addrs caller st.env nextEnv req _ _ hDist hTok hRec5 hFlow
    obtain ⟨hPool, hCtrl, hSw⟩ := poolOutController_bals hDist hTok hRecP hRecC hRecS hFlow
    unfold controllerWithdrawFlow at hFlow
    have hMOut : mOut = { req.market with cash := req.market.cash - req.amount, totalSupplied := req.market.totalSupplied - req.amount } :=
      (poolOutControllerFlow_spec hDist hTok hRec5 hFlow).2.1
    have hAOut : aOut = { req.account with collateral := req.account.collateral - req.amount } :=
      (poolOutControllerFlow_spec hDist hTok hRec5 hFlow).2.2.1
    subst hMOut; subst hAOut
    have hOldM := hMktInv req.tokenId hIn; rw [← hMktEq] at hOldM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPool]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSw]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrl]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | repay req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut, refund⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPosOff, hRefNN, hSumOff, hDebtNN, _, hPool, hSlot, _⟩ :=
      controllerRepayFlow_conservation_and_isolation st.addrs st.env nextEnv req _ _ refund hDist hTok hFlow
    obtain ⟨_, hCtrl, hSw, _⟩ := controllerRepay_ctrl_router_bals hDist hTok hFlow
    have hMA : mOut = { req.market with
        cash := req.market.cash + min req.amountOffered req.account.debt
        totalBorrowed := req.market.totalBorrowed - min req.amountOffered req.account.debt } ∧
        aOut = { req.account with debt := req.account.debt - min req.amountOffered req.account.debt } := by
      unfold controllerRepayFlow at hFlow
      obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
      obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow; obtain ⟨_, _, hR⟩ := result_bind_ok hFlow
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.1.symm⟩
    rw [hMA.1, hMA.2]
    have hOldM := hMktInv req.tokenId hIn; rw [← hMktEq] at hOldM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPool]
        have hMinNN : 0 ≤ min req.amountOffered req.account.debt := le_min hPosOff.le hOldA.2.1
        omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSw]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrl]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hMA.2] at hDebtNN; exact ⟨hOldA.1, hDebtNN, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | liquidate req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have hCond := requireCond_eq_ok hC; rw [Bool.and_eq_true] at hCond
    have ⟨hColIn, hDebtIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq⟩ := of_decide_eq_true hCond.1
    have hNoCollapse : isSocializableBadDebt
        (assetUsdWad (req.account.debt - req.netRepay) req.debtPriceWad req.debtDecimals)
        (assetUsdWad (req.account.collateral - req.seizedGross) req.colPriceWad req.colDecimals) = false := by
      simpa using hCond.2
    obtain ⟨⟨⟨aOut, seizedNet, protFee, socialized⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn
    have hColTok := hTokDisj req.colTokenId hColIn
    obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, hSlot, _⟩ :=
      controllerLiquidateFlow_conservation_and_isolation st.addrs st.env nextEnv req aOut seizedNet protFee socialized
        hDist hDebtTok hColTok hTokDiff.symm hFlow
    obtain ⟨hColNN, hDebtNN, hColAltEq, hDebtAltEq, hProtNN, hSeizLeCash, hSeizAdd,
        hPoolDebt, hPoolCol, hCtrlDebt, hCtrlCol, hSwDebt, hSwCol⟩ :=
      controllerLiquidate_bals hDist hDebtTok hColTok hTokDiff hNoCollapse hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; rw [← hDMktEq] at hOldDM
    have hOldCM := hMktInv req.colTokenId hColIn; rw [← hCMktEq] at hOldCM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hNRNN : 0 ≤ req.netRepay := by
      unfold LiquidateRequest.netRepay
      exact le_min (by
        unfold controllerLiquidateFlow at hFlow
        obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
        obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟩, hB1, _⟩ := result_bind_ok hF
        exact le_of_lt (of_decide_eq_true (requireCond_eq_ok hB1)).1) hOldA.2.1
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp only [updateFn, ↓reduceIte]; rw [hPoolCol]; omega
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp only [updateFn, hEqC, ↓reduceIte]; rw [hPoolDebt]; omega
        · simp only [updateFn, hEqC, hEqD, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hSwCol]; exact hSwInv req.colTokenId hColIn
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hSwDebt]; exact hSwInv req.debtTokenId hDebtIn
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hCtrlCol]; exact hCtrlInv req.colTokenId hColIn
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hCtrlDebt]; exact hCtrlInv req.debtTokenId hDebtIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]
        exact ⟨hColNN, hDebtNN, hColAltEq ▸ hOldA.2.2.1, hDebtAltEq ▸ hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp only [updateFn, ↓reduceIte, hCMktEq]; exact ⟨by omega, le_refl _⟩
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp only [updateFn, hEqC, ↓reduceIte, hDMktEq]; exact ⟨le_refl _, le_refl _⟩
        · simp [updateFn, hEqC, hEqD]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | flash_loan caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hMktEq, hRecvC, hRecvS, hRecv5⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, fee⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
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
      obtain ⟨e1, h1, hF⟩ := result_bind_ok hFlow; obtain ⟨⟨⟩, hC1, hF⟩ := result_bind_ok hF
      have hCond1 := requireCond_eq_ok hC1; rw [Bool.and_eq_true] at hCond1
      have hRecvP := (of_decide_eq_true hCond1.2).2.2.1
      obtain ⟨⟨ret, mid⟩, hInv, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; obtain ⟨_, rfl⟩ := hR
      obtain ⟨childSt, _, hRun, rfl⟩ := HostBridge.invokeContract_elim hInv
      obtain ⟨stPay, stCb, allowed, stAfterAllow, stAfterPull, s2,
          hPay, _, ⟨vCb, hCall⟩, _, hAllow, _, hPull, _, hSet, hCh⟩ := poolFlashLoanBody_ok_elim hRun
      subst hCh
      obtain ⟨_, hSetSlot⟩ := nestedStorageSet_elim hSet
      obtain ⟨_, hAllowStore⟩ := nestedSacAllowance_elim hAllow
      have hPayEff := (nestedSacTransfer_balance_effect hPay).2.2 hRecvP.symm
      have hPullEff := (nestedSacTransferFrom_balance_effect hPull).2.2 hRecvP
      have hCbOther : ∀ p, p ≠ req.receiverId → p ≠ st.addrs.poolId →
          sacBalOf req.tokenId stCb.store p = sacBalOf req.tokenId stPay.store p := by
        intro p hpR hpP
        obtain ⟨stInner, hCbRun, rfl⟩ := flashCallback_unfold hCall
        unfold flashCallbackBody at hCbRun
        cases hCbKind : req.callback with
        | approveRepayment _ _ =>
          rw [hCbKind] at hCbRun
          obtain ⟨⟨⟩, stApp, hApp, hCbPure⟩ := exceptState_bind_ok hCbRun
          dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hCbPure
          have hIn' : stApp = stInner := (Prod.mk.inj hCbPure).2; subst hIn'
          obtain ⟨_, _, hAppSlot⟩ := nestedSacApprove_elim hApp
          exact sacBalOf_eq_of_slot_eq (hAppSlot _ (by simp))
        | directPush _ =>
          rw [hCbKind] at hCbRun
          obtain ⟨⟨⟩, stPush, hPush, hCbPure⟩ := exceptState_bind_ok hCbRun
          dsimp only [ExceptT.run, Pure.pure, ExceptT.pure] at hCbPure
          have hIn' : stPush = stInner := (Prod.mk.inj hCbPure).2; subst hIn'
          exact ((nestedSacTransfer_balance_effect hPush).2.2 hRecvP).2.2 p hpR hpP
      have hParty : ∀ p, p ≠ req.receiverId → p ≠ st.addrs.poolId →
          sacBalOf req.tokenId s2.store p = sacBalOf req.tokenId st.env.state.store p := by
        intro p hpR hpP
        rw [sacBalOf_eq_of_slot_eq (hSetSlot _ fun h => hTok.1 (congrArg Storage.Slot.contract h)),
          hPullEff.2.2 p hpR hpP, show sacBalOf req.tokenId stAfterAllow.store p =
            sacBalOf req.tokenId stCb.store p by simp [sacBalOf, hAllowStore],
          hCbOther p hpR hpP, hPayEff.2.2 p hpP hpR]
        exact requireAuth_preserves_sacBal h1 req.tokenId p
      exact ⟨hParty st.addrs.controllerId hRecvC.symm (dist_PC hDist).symm,
        hParty st.addrs.swapAggregatorId hRecvS.symm (dist_pairs hDist).2.1.2.1.symm⟩
    have hMOutEq : mOut = { req.market with cash := req.market.cash + fee, revenue := req.market.revenue + fee } := by
      unfold poolFlashLoanFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      rw [← hR.1.2]; exact hR.1.1.symm
    rw [hMOutEq]
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, hAcctInv⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid _ _ => ⟨rfl, ?_⟩⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPoolEq.2, hMktEq]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hFlCtrlSw.2]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hFlCtrlSw.1]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq, hFeeNN]
      · simp [updateFn, hEq]
    · exact hSlot _ (by simp) (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
  | flash_position req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hDebtIn, hColIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq, hRecvS, hRecv5⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, debtMktOut, colMktOut, colDeposit, fee⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn
    have hColTok := hTokDisj req.colTokenId hColIn
    have hP5 : st.addrs.poolId ∈ st.addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
    have hC5 : st.addrs.controllerId ∈ st.addrs.fiveParties := by simp [ProtocolAddrs.fiveParties]
    obtain ⟨_, hPosAmt, hLeCash, _, hDM1, hDM2, hDM3, _, _, hColPos, hCM1, hCM2, hCM3,
        hADebt, hACol, hADebtPos, hAColPos, _, hCtrlDebt, hCtrlCol, _, _, hSlot, _⟩ :=
      flashPositionFlow_accounting_conservation_and_isolation st.addrs (.contract st.addrs.userId)
        st.env nextEnv req aOut debtMktOut colMktOut colDeposit fee st.addrs.fiveParties
        hDist hDebtTok hColTok hTokDiff (st.addrs.fiveParties_nodup hDist) hP5 hC5 hRecv5 hFlow
    obtain ⟨hPoolDebt, hPoolCol, hSwDebt, hSwCol⟩ :=
      flashPositionFlow_pool_and_router_bals hDist hDebtTok hColTok hTokDiff hRecvS hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; rw [← hDMktEq] at hOldDM
    have hOldCM := hMktInv req.colTokenId hColIn; rw [← hCMktEq] at hOldCM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hMktsEq : debtMktOut.totalSupplied = req.debtMarket.totalSupplied ∧
        colMktOut.totalBorrowed = req.colMarket.totalBorrowed := by
      unfold flashPositionFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      have hR' := ok.injEq.mp hR
      obtain ⟨_, rfl, rfl, _, _⟩ := (Prod.mk.inj hR').1; exact ⟨rfl, rfl⟩
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp only [updateFn, ↓reduceIte]; rw [hPoolCol, hCM1, hCM2, hCM3, hMktsEq.2]; omega
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp only [updateFn, hEqC, ↓reduceIte]; rw [hPoolDebt, hDM1, hDM2, hDM3, hMktsEq.1]; omega
        · simp only [updateFn, hEqC, hEqD, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hSwCol]; exact hSwInv req.colTokenId hColIn
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hSwDebt]; exact hSwInv req.debtTokenId hDebtIn
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hCtrlCol]; exact hCtrlInv req.colTokenId hColIn
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hCtrlDebt]; exact hCtrlInv req.debtTokenId hDebtIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]
        have hAlt : aOut.collateralAlt = req.account.collateralAlt ∧ aOut.debtAlt = req.account.debtAlt := by
          unfold flashPositionFlow at hFlow
          obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
          obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
          obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
          obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
          obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
          obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
          have hR' := ok.injEq.mp hR
          obtain ⟨rfl, _, _, _, _⟩ := (Prod.mk.inj hR').1; exact ⟨rfl, rfl⟩
        rw [hAlt.1, hAlt.2]; exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp [updateFn, hCM3, hCMktEq]
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp [updateFn, hEqC, hDM3, hDMktEq]
        · simp [updateFn, hEqC, hEqD]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | multiply req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hDebtIn, hColIn, hTokDiff, hHub, hAidLt, hDMktEq, hCMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, totalCol⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn
    have hColTok := hTokDisj req.colTokenId hColIn
    obtain ⟨_, _, _, _, _, _, _, hCtrlDebt, hCtrlCol, hSlot, _⟩ :=
      multiplyFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee totalCol
        hDist hDebtTok hColTok hFlow
    obtain ⟨hDebtPos, hFeeNN, hFeeLt, hLeCash, hInitPos, hSwColNN, hTotColEq, hSfNN, hSfLe,
        hPoolDebt, hPoolCol, hSwDebt, hSwCol⟩ :=
      multiplyFlow_pool_and_router_bals hDist hDebtTok hColTok hFlow
    have hOldDM := hMktInv req.debtTokenId hDebtIn; rw [← hDMktEq] at hOldDM
    have hOldCM := hMktInv req.colTokenId hColIn; rw [← hCMktEq] at hOldCM
    have hOldSwD := hSwInv req.debtTokenId hDebtIn
    have hOldSwC := hSwInv req.colTokenId hColIn
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hAOutEq : aOut = { req.account with collateral := req.account.collateral + totalCol, debt := req.account.debt + req.debtAmount } := by
      unfold multiplyFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, hTc⟩, _⟩ := hR; simp [hTc]
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp only [updateFn, ↓reduceIte]; rw [hPoolCol, hTotColEq]; omega
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp only [updateFn, hEqC, ↓reduceIte]; rw [hPoolDebt]; omega
        · simp only [updateFn, hEqC, hEqD, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hSwCol]; dsimp only; exact ⟨hOldSwC.1, by have := hOldSwC.2; omega⟩
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hSwDebt]; dsimp only; exact ⟨hOldSwD.1, by have := hOldSwD.2; omega⟩
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; rw [hCtrlCol]; exact hCtrlInv req.colTokenId hColIn
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; rw [hCtrlDebt]; exact hCtrlInv req.debtTokenId hDebtIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hAOutEq]; dsimp only
        exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqC : tok = req.colTokenId
      · subst hEqC; simp [updateFn, hCMktEq]
      · by_cases hEqD : tok = req.debtTokenId
        · subst hEqD; simp [updateFn, hEqC, hDMktEq, hFeeNN]
        · simp [updateFn, hEqC, hEqD]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | repay_with_collateral req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hColIn, hDebtIn, hTokDiff, hHub, hAidLt, hCMktEq, hDMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, excess⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hColTok := hTokDisj req.colTokenId hColIn
    have hDebtTok := hTokDisj req.debtTokenId hDebtIn
    obtain ⟨_, _, _, _, _, _, _, _, hCtrlCol, hCtrlDebt, hSlot, _⟩ :=
      repayWithCollateralFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee excess
        hDist hColTok hDebtTok hFlow
    obtain ⟨hColPos, hColLeA, hColLeCash, hSwDNN, hSfNN, hSfLe, hPoolCol, hPoolDebt, hSwCol, hSwDebt⟩ :=
      repayWithCollateralFlow_pool_and_router_bals hDist hColTok hDebtTok hFlow
    have hOldCM := hMktInv req.colTokenId hColIn; rw [← hCMktEq] at hOldCM
    have hOldDM := hMktInv req.debtTokenId hDebtIn; rw [← hDMktEq] at hOldDM
    have hOldSwC := hSwInv req.colTokenId hColIn
    have hOldSwD := hSwInv req.debtTokenId hDebtIn
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hAOutEq : aOut = { req.account with
        collateral := req.account.collateral - req.colAmount
        debt := req.account.debt - min req.swappedDebtOut req.account.debt } := by
      unfold repayWithCollateralFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟨_, dOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hDO := (swapLeg_spec hDist hColTok hDebtTok hTokDiff hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hDO]
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqD : tok = req.debtTokenId
      · subst hEqD; simp only [updateFn, ↓reduceIte]; rw [hPoolDebt]
        have hMinNN : 0 ≤ min req.swappedDebtOut req.account.debt := le_min hSwDNN.le hOldA.2.1
        omega
      · by_cases hEqC : tok = req.colTokenId
        · subst hEqC; simp only [updateFn, hEqD, ↓reduceIte]; rw [hPoolCol]; omega
        · simp only [updateFn, hEqD, hEqC, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqD : tok = req.debtTokenId
      · subst hEqD; rw [hSwDebt]; dsimp only; exact ⟨hOldSwD.1, by have := hOldSwD.2; omega⟩
      · by_cases hEqC : tok = req.colTokenId
        · subst hEqC; rw [hSwCol]; dsimp only; exact ⟨hOldSwC.1, by have := hOldSwC.2; omega⟩
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqD : tok = req.debtTokenId
      · subst hEqD; rw [hCtrlDebt]; exact hCtrlInv req.debtTokenId hDebtIn
      · by_cases hEqC : tok = req.colTokenId
        · subst hEqC; rw [hCtrlCol]; exact hCtrlInv req.colTokenId hColIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqC (congrArg Storage.Slot.contract h))
              (fun _ h => hEqD (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hAOutEq]; dsimp only
        exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqD : tok = req.debtTokenId
      · subst hEqD; simp [updateFn, hDMktEq]
      · by_cases hEqC : tok = req.colTokenId
        · subst hEqC; simp [updateFn, hEqD, hCMktEq]
        · simp [updateFn, hEqD, hEqC]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hColTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hDebtTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | swap_collateral caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hOldIn, hNewIn, hTokDiff, hHub, hAidLt, hOMktEq, hNMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, newColOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hOldTok := hTokDisj req.oldColTokenId hOldIn
    have hNewTok := hTokDisj req.newColTokenId hNewIn
    obtain ⟨_, _, _, _, _, _, _, hCtrlOld, hCtrlNew, hSlot, _⟩ :=
      swapCollateralFlow_conservation_no_stranded_and_isolation st.addrs caller st.env nextEnv req aOut swapFee newColOut
        hDist hOldTok hNewTok hFlow
    obtain ⟨hFromPos, hFromLeA, hFromLeCash, hSwNNN, hSfNN, hSfLe, rfl,
        hPoolOld, hPoolNew, hSwOld, hSwNew⟩ :=
      swapCollateralFlow_pool_and_router_bals hDist hOldTok hNewTok hFlow
    have hOldOM := hMktInv req.oldColTokenId hOldIn; rw [← hOMktEq] at hOldOM
    have hOldNM := hMktInv req.newColTokenId hNewIn; rw [← hNMktEq] at hOldNM
    have hOldSwO := hSwInv req.oldColTokenId hOldIn
    have hOldSwN := hSwInv req.newColTokenId hNewIn
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hAOutEq : aOut = { req.account with
        collateral := req.account.collateral - req.fromAmount
        collateralAlt := req.account.collateralAlt + req.swappedNewColOut } := by
      unfold swapCollateralFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨⟨⟨_, nOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hNO := (swapLeg_spec hDist hOldTok hNewTok hTokDiff hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hNO]
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqN : tok = req.newColTokenId
      · subst hEqN; simp only [updateFn, ↓reduceIte]; rw [hPoolNew]; omega
      · by_cases hEqO : tok = req.oldColTokenId
        · subst hEqO; simp only [updateFn, hEqN, ↓reduceIte]; rw [hPoolOld]; omega
        · simp only [updateFn, hEqN, hEqO, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqN : tok = req.newColTokenId
      · subst hEqN; rw [hSwNew]; dsimp only; exact ⟨hOldSwN.1, by have := hOldSwN.2; omega⟩
      · by_cases hEqO : tok = req.oldColTokenId
        · subst hEqO; rw [hSwOld]; dsimp only; exact ⟨hOldSwO.1, by have := hOldSwO.2; omega⟩
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqN : tok = req.newColTokenId
      · subst hEqN; rw [hCtrlNew]; exact hCtrlInv req.newColTokenId hNewIn
      · by_cases hEqO : tok = req.oldColTokenId
        · subst hEqO; rw [hCtrlOld]; exact hCtrlInv req.oldColTokenId hOldIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hAOutEq]; dsimp only
        exact ⟨by omega, hOldA.2.1, by omega, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqN : tok = req.newColTokenId
      · subst hEqN; simp [updateFn, hNMktEq]
      · by_cases hEqO : tok = req.oldColTokenId
        · subst hEqO; simp [updateFn, hEqN, hOMktEq]
        · simp [updateFn, hEqN, hEqO]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hOldTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hNewTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | swap_debt req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hOldIn, hNewIn, hTokDiff, hHub, hAidLt, hOMktEq, hNMktEq, hAcctEq, hSwLiq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, swapFee, excess⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    have hOldTok := hTokDisj req.oldDebtTokenId hOldIn
    have hNewTok := hTokDisj req.newDebtTokenId hNewIn
    obtain ⟨_, _, _, _, _, _, _, _, hCtrlNew, hCtrlOld, hSlot, _⟩ :=
      swapDebtFlow_conservation_no_stranded_and_isolation st.addrs st.env nextEnv req aOut swapFee excess
        hDist hOldTok hNewTok hFlow
    obtain ⟨hNewPos, hFeeNN, hFeeLt, hLeCash, hSwONN, hSfNN, hSfLe,
        hPoolNew, hPoolOld, hSwNew, hSwOld⟩ :=
      swapDebtFlow_pool_and_router_bals hDist hOldTok hNewTok hFlow
    have hOldOM := hMktInv req.oldDebtTokenId hOldIn; rw [← hOMktEq] at hOldOM
    have hOldNM := hMktInv req.newDebtTokenId hNewIn; rw [← hNMktEq] at hOldNM
    have hOldSwN := hSwInv req.newDebtTokenId hNewIn
    have hOldSwO := hSwInv req.oldDebtTokenId hOldIn
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hAOutEq : aOut = { req.account with
        debt := req.account.debt - min req.swappedOldDebtOut req.account.debt
        debtAlt := req.account.debtAlt + req.newDebtAmount } := by
      unfold swapDebtFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨⟨⟨_, oOut⟩, _⟩, hSw, hF⟩ := result_bind_ok hF
      have hOO := (swapLeg_spec hDist hNewTok hOldTok hTokDiff.symm hSw).2.2.2.1
      obtain ⟨_, _, hR⟩ := result_bind_ok hF; simp only [ok.injEq, Prod.mk.injEq] at hR
      obtain ⟨⟨rfl, _, _⟩, _⟩ := hR; simp [hOO]
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEqO : tok = req.oldDebtTokenId
      · subst hEqO; simp only [updateFn, ↓reduceIte]; rw [hPoolOld]
        have hMinNN : 0 ≤ min req.swappedOldDebtOut req.account.debt := le_min hSwONN.le hOldA.2.1
        omega
      · by_cases hEqN : tok = req.newDebtTokenId
        · subst hEqN; simp only [updateFn, hEqO, ↓reduceIte]; rw [hPoolNew]; omega
        · simp only [updateFn, hEqO, hEqN, ↓reduceIte]
          have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hPEq]; exact hMktInv tok hT
    · by_cases hEqO : tok = req.oldDebtTokenId
      · subst hEqO; rw [hSwOld]; dsimp only; exact ⟨hOldSwO.1, by have := hOldSwO.2; omega⟩
      · by_cases hEqN : tok = req.newDebtTokenId
        · subst hEqN; rw [hSwNew]; dsimp only; exact ⟨hOldSwN.1, by have := hOldSwN.2; omega⟩
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · by_cases hEqO : tok = req.oldDebtTokenId
      · subst hEqO; rw [hCtrlOld]; exact hCtrlInv req.oldDebtTokenId hOldIn
      · by_cases hEqN : tok = req.newDebtTokenId
        · subst hEqN; rw [hCtrlNew]; exact hCtrlInv req.newDebtTokenId hNewIn
        · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
              sacBalOf tok st.env.state.store st.addrs.controllerId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqN (congrArg Storage.Slot.contract h))
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
          rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hAOutEq]; dsimp only
        exact ⟨hOldA.1, by omega, hOldA.2.2.1, by omega⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEqO : tok = req.oldDebtTokenId
      · subst hEqO; simp [updateFn, hOMktEq]
      · by_cases hEqN : tok = req.newDebtTokenId
        · subst hEqN; simp [updateFn, hEqO, hNMktEq, hFeeNN]
        · simp [updateFn, hEqO, hEqN]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hNewTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun _ h => hOldTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_CSw hDist) (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | migrate_blend caller req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hHub, hAidLt, hAcctEq, hBlNeSw, hDebtLegsOk, hColLegsOk, hAllNodup⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨aOut, debtMkts, colMkts⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    dsimp only at hRet; have hRet' := ok.injEq.mp hRet; subst hRet'
    unfold migrateBlendFlow at hFlow
    obtain ⟨e1, h1, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨_, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨dm, e2⟩, hDebt, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨cm, e3⟩, hCol, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨⟨⟩, _, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨e4, h4, hFlow⟩ := result_bind_ok hFlow
    obtain ⟨e5, h5, hRetF⟩ := result_bind_ok hFlow
    simp only [ok.injEq, Prod.mk.injEq] at hRetF
    obtain ⟨⟨rfl, hDm, hCm⟩, rfl⟩ := hRetF
    rw [List.nodup_append] at hAllNodup
    obtain ⟨hDebtNodup, hColNodup, hDisjDC⟩ := hAllNodup
    have hE1MktInv : ∀ tok ∈ st.tokens, 0 ≤ (st.markets tok).cash ∧
        (st.markets tok).cash ≤ sacBalOf tok e1.state.store st.addrs.poolId ∧ 0 ≤ (st.markets tok).revenue ∧
        (st.markets tok).totalSupplied + (st.markets tok).revenue ≤
          (st.markets tok).cash + (st.markets tok).totalBorrowed := by
      intro tok hT; rw [requireAuth_preserves_sacBal h1]; exact hMktInv tok hT
    have hE1SwInv : ∀ tok ∈ st.tokens, 0 ≤ st.routerReserved tok ∧
        st.routerReserved tok ≤ sacBalOf tok e1.state.store st.addrs.swapAggregatorId := by
      intro tok hT; rw [requireAuth_preserves_sacBal h1]; exact hSwInv tok hT
    obtain ⟨hDebtNN, hDebtMInv, hE2Sw, hE2Ctrl, hDebtNotIn, hE2Acct⟩ :=
      migrateDebtLegs_pool_inv hDist hBlNeSw hTokDisj hDebtNodup hDebtLegsOk hE1MktInv hE1SwInv hDebt
    have hColLegsOk1 : ∀ w ∈ req.withdrawLegs, w.tokenId ∈ st.tokens ∧ w.tokenId ≠ req.blendPoolId ∧
        w.market = updateMarketsPairs st.markets ((req.debtLegs.map (·.tokenId)).zip dm) w.tokenId := by
      intro w hw; have hw0 := hColLegsOk w hw
      have hNotD : w.tokenId ∉ req.debtLegs.map (·.tokenId) :=
        fun hD => hDisjDC w.tokenId hD w.tokenId (List.mem_map.mpr ⟨w, hw, rfl⟩) rfl
      exact ⟨hw0.1, hw0.2.1, by rw [hDebtNotIn w.tokenId hNotD, hw0.2.2]⟩
    have hE2SwInv : ∀ tok ∈ st.tokens, 0 ≤ st.routerReserved tok ∧
        st.routerReserved tok ≤ sacBalOf tok e2.state.store st.addrs.swapAggregatorId := by
      intro tok hT; rw [hE2Sw tok hT]; exact hE1SwInv tok hT
    obtain ⟨hColPos, hColMInv, hE3Sw, hE3Ctrl, hE3Acct⟩ :=
      migrateWithdrawLegs_pool_inv hDist hBlNeSw hTokDisj hColNodup hColLegsOk1
        (fun tok hT => (hDebtMInv tok hT).2) hE2SwInv hCol
    obtain ⟨_, hTailBal, hTailSlot, _⟩ := commitAccountEmit_spec h4 h5
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    have hSumDebtNN : 0 ≤ (req.debtLegs.map (·.repayActual)).sum :=
      List.sum_nonneg fun x hx => by
        obtain ⟨d, hd, rfl⟩ := List.mem_map.mp hx; exact hDebtNN d hd
    have hSumColNN : 0 ≤ (req.withdrawLegs.map (·.sweptAmount)).sum :=
      List.sum_nonneg fun x hx => by
        obtain ⟨w, hw, rfl⟩ := List.mem_map.mp hx; exact le_of_lt (hColPos w hw)
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.poolId, ← hCm, ← hDm]
      exact (hColMInv tok hT).2
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.swapAggregatorId, hE3Sw tok hT, hE2Sw tok hT,
        requireAuth_preserves_sacBal h1]
      exact hSwInv tok hT
    · rw [hTailBal tok (hTokDisj tok hT).2.1 st.addrs.controllerId, hE3Ctrl tok hT, hE2Ctrl tok hT,
        requireAuth_preserves_sacBal h1]
      exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]
        exact ⟨by omega, by omega, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · rw [← hCm, ← hDm]
      refine ⟨?_, le_refl _⟩
      exact (hDebtMInv tok hT).1 ▸ (hColMInv tok hT).1 ▸ le_refl _
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], ?_⟩
      rw [hTailSlot _ (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm),
        hE3Acct aid, hE2Acct aid, HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp)]
  | swap_aggregator req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hOut, hTrP, hTrC, hRecP, hRecC, hVenP, hVenC, hTr6, hRec6, hVen6, hPrevEq⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨staticFee, refFee, payout⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTokIn := hTokDisj req.tokenIn hIn
    have hTokOut := hTokDisj req.tokenOut hOut
    have hSw6 : st.addrs.swapAggregatorId ∈ st.addrs.allParties := by simp [ProtocolAddrs.allParties]
    obtain ⟨hTokNe, _, _, _, _, _, _, hSfNN, hRfNN, _, _, _, _, _, _, hSwIn, hSwOut, hResBound, hSlot⟩ :=
      swapAggregatorReserve_conservation_and_bounds st.addrs st.env nextEnv req staticFee refFee payout
        st.addrs.allParties hTokIn hTokOut hDist hTr6 hRec6 hSw6 hVen6 hFlow
    obtain ⟨hOtherBals, hAcctSlot⟩ :=
      swapAggregatorReserve_other_bals_and_slots hDist hTokIn hTokOut hTrP hTrC hRecP hRecC hVenP hVenC hFlow
    have hOldSwO := hSwInv req.tokenOut hOut
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, hAcctInv⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid _ _ => ⟨rfl, hAcctSlot aid⟩⟩
    · rw [(hOtherBals tok (hTokDisj tok hT)).1]; exact hMktInv tok hT
    · by_cases hEqO : tok = req.tokenOut
      · subst hEqO; simp only [updateFn, ↓reduceIte]; rw [hSwOut]
        exact ⟨by omega, by omega⟩
      · simp only [updateFn, hEqO, ↓reduceIte]
        by_cases hEqI : tok = req.tokenIn
        · subst hEqI; rw [hSwIn]; exact hSwInv req.tokenIn hIn
        · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
              sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
            sacBalOf_eq_of_slot_eq (hSlot _ (by simp)
              (fun _ h => hEqI (congrArg Storage.Slot.contract h))
              (fun _ h => hEqO (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h))
              (fun h => (hTokDisj tok hT).2.2.1 (congrArg Storage.Slot.contract h)))
          rw [hSEq]; exact hSwInv tok hT
    · rw [(hOtherBals tok (hTokDisj tok hT)).2]; exact hCtrlInv tok hT
    · by_cases hEqO : tok = req.tokenOut
      · subst hEqO; simp only [updateFn, ↓reduceIte]; exact ⟨le_refl _, by omega⟩
      · simp [updateFn, hEqO]
  | defindex_deposit req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq⟩ := of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPos, _, _, _, hDefxBal, hPoolBal, hSlot⟩ :=
      defindexDepositFlow_conservation_and_isolation st.addrs st.env nextEnv req mOut aOut hDist hTok hFlow
    obtain ⟨hCtrlBal, hSwBal⟩ := defindexDeposit_pool_ctrl_router hDist hTok hFlow
    have hMA : mOut = { req.market with
        cash := req.market.cash + req.amount
        totalSupplied := req.market.totalSupplied + req.amount } ∧
        aOut = { req.account with collateral := req.account.collateral + req.amount } := by
      unfold defindexDepositFlow at hFlow
      obtain ⟨_, _, hF⟩ := result_bind_ok hFlow; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hF⟩ := result_bind_ok hF
      obtain ⟨_, _, hF⟩ := result_bind_ok hF; obtain ⟨_, _, hR⟩ := result_bind_ok hF
      simp only [ok.injEq, Prod.mk.injEq] at hR; exact ⟨hR.1.1.symm, hR.1.2.symm⟩
    rw [hMA.1, hMA.2]
    have hOldM := hMktInv req.tokenId hIn
    have hOldA := hAcctInv req.accountId
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPoolBal, hMktEq]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.2 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSwBal]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.2 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrlBal]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.2.2 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hAcctEq]
        exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_DC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩
  | defindex_withdraw vault req =>
    unfold stepProtocol at hStep
    obtain ⟨⟨⟩, hC, hStep⟩ := result_bind_ok hStep
    have ⟨hIn, hHub, hAidLt, hMktEq, hAcctEq, hRecP, hRecC, hRecS, hRec6⟩ :=
      of_decide_eq_true (requireCond_eq_ok hC)
    obtain ⟨⟨⟨mOut, aOut, isFull, actualPaid⟩, nextEnv⟩, hFlow, hRet⟩ := result_bind_ok hStep
    have hRet' := ok.injEq.mp hRet; subst hRet'
    have hTok := hTokDisj req.tokenId hIn
    obtain ⟨hPaidPos, hLeCol, hLeCash, rfl, rfl, hPoolBal, hCtrlBal, hSwBal, hSlot⟩ :=
      defindexWithdrawBounded_pool_ctrl_router hDist hTok hRecP hRecC hRecS hFlow
    have hOldM := hMktInv req.tokenId hIn; rw [← hMktEq] at hOldM
    have hOldA := hAcctInv req.accountId; rw [← hAcctEq] at hOldA
    refine ⟨⟨hDist, hTokNodup, hTokDisj, fun tok hT => ?_, fun tok hT => ?_, fun tok hT => ?_, fun aid => ?_⟩,
      rfl, rfl, rfl, fun tok hT => ?_, fun aid hAidLt2 hTouch => ?_⟩
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp only [updateFn, ↓reduceIte]; rw [hPoolBal]; omega
      · simp only [updateFn, hEq, ↓reduceIte]
        have hPEq : sacBalOf tok nextEnv.state.store st.addrs.poolId = sacBalOf tok st.env.state.store st.addrs.poolId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (hTokDisj tok hT).2.2.2
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hPEq]; exact hMktInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hSwBal]; exact hSwInv req.tokenId hIn
      · have hSEq : sacBalOf tok nextEnv.state.store st.addrs.swapAggregatorId =
            sacBalOf tok st.env.state.store st.addrs.swapAggregatorId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (hTokDisj tok hT).2.2.2
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hSEq]; exact hSwInv tok hT
    · by_cases hEq : tok = req.tokenId
      · subst hEq; rw [hCtrlBal]; exact hCtrlInv req.tokenId hIn
      · have hCEq : sacBalOf tok nextEnv.state.store st.addrs.controllerId =
            sacBalOf tok st.env.state.store st.addrs.controllerId :=
          sacBalOf_eq_of_slot_eq (hSlot _ (by simp) (fun _ h => hEq (congrArg Storage.Slot.contract h))
            (fun h => (hTokDisj tok hT).1 (congrArg Storage.Slot.contract h))
            (hTokDisj tok hT).2.2.2
            (fun h => (hTokDisj tok hT).2.1 (congrArg Storage.Slot.contract h)))
        rw [hCEq]; exact hCtrlInv tok hT
    · by_cases hEq : aid = req.accountId
      · subst hEq; simp only [updateFn, ↓reduceIte]; exact ⟨by omega, hOldA.2.1, hOldA.2.2.1, hOldA.2.2.2⟩
      · simp only [updateFn, hEq, ↓reduceIte]; exact hAcctInv aid
    · by_cases hEq : tok = req.tokenId
      · subst hEq; simp [updateFn, hMktEq]
      · simp [updateFn, hEq]
    · simp only [ProtocolStep.touchesAccount, decide_eq_false_iff_not] at hTouch
      have hNe : req.accountId ≠ aid := fun h => hTouch h
      refine ⟨by simp [updateFn, hNe.symm], hSlot _ (by simp)
        (fun _ h => hTok.2.1 (congrArg Storage.Slot.contract h).symm)
        (fun h => (dist_PC hDist).symm (congrArg Storage.Slot.contract h))
        (dist_DC hDist).symm
        (fun h => controllerAccountCodec_encodeKey_ne hAidLt hAidLt2 hNe (congrArg Storage.Slot.key h).symm)⟩

/-- Master multi-step `NoExternalDrain` induction theorem over arbitrary finite traces
`steps : List ProtocolStep` starting from any `GlobalSolvencyInv` state `st0`:
preserves `GlobalSolvencyInv` at every step, preserves pool double-entry solvency & non-decreasing
revenue, maintains `sacBal(router) ≥ ReservedTotal` non-drain, preserves controller pre-existing
custody, and keeps any untouched user account completely unchanged. -/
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
    refine ⟨hInv0, rfl, rfl, rfl, fun tok hT => ?_, fun _ _ _ => ⟨rfl, rfl⟩⟩
    exact ⟨le_refl _, le_refl _, (hInv0.2.2.2.2.1 tok hT).2, hInv0.2.2.2.2.2.1 tok hT,
      (hInv0.2.2.2.1 tok hT).2.1, (hInv0.2.2.2.1 tok hT).2.2.2⟩
  | cons s rest ih =>
    unfold runProtocolTrace at hTrace
    obtain ⟨st1, hStep, hRest⟩ := result_bind_ok hTrace
    obtain ⟨hInv1, hA1, hT1, hC1, hMon1, hUnt1⟩ := stepProtocol_preserves_inv st0 st1 s hInv0 hStep
    obtain ⟨hInvN, hAN, hTN, hCN, hMonN, hUntN⟩ := ih st1 stN hInv1 hRest
    refine ⟨hInvN, hAN.trans hA1, hTN.trans hT1, hCN.trans hC1, fun tok hT => ?_, fun aid hAidLt hNone => ?_⟩
    · have hT' : tok ∈ st1.tokens := hT1 ▸ hT
      have hM1 := hMon1 tok hT
      have hMN := hMonN tok hT'
      rw [← hA1, ← hC1]
      exact ⟨hM1.1.trans hMN.1, hM1.2.trans hMN.2.1, hMN.2.2.1, hMN.2.2.2.1, hMN.2.2.2.2.1, hMN.2.2.2.2.2⟩
    · have hs := hNone s (by simp)
      have hr : ∀ s' ∈ rest, s'.touchesAccount aid = false := fun s' hs' => hNone s' (by simp [hs'])
      have hU1 := hUnt1 aid hAidLt hs
      have hUN := hUntN aid hAidLt hr
      rw [hA1] at hUN
      exact ⟨hUN.1.trans hU1.1, hUN.2.trans hU1.2⟩

end MasterNoExternalDrain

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
    unfold mockSwapAggregatorBody mockSwapAggregatorClassicBody
    have hNotSlip : ¬ ((2000 : Int) < 1900) := by decide
    simp only [swapReq, wAddrs, hFeeVal, hNotSlip, ↓reduceIte, Bool.false_eq_true, Bind.bind, ExceptT.bind, ExceptT.bindCont,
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
  have hCond : (!swapReq.coMingleReserves &&
      decide (0 < swapReq.amountIn ∧ 0 < swapReq.minOut ∧ swapReq.feeBps ≤ SWAP_FEE_CAP ∧ 0 ≤ swapReq.amountOut)) = true := by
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

private theorem consumeFirst_cons_of_singleton {α β : Type} (step : α → Option (β × α))
    (head next : α) (tail : List α)
    (hSing : Auth.consumeFirst step [head] = some [next]) :
    Auth.consumeFirst step (head :: tail) = some (next :: tail) := by
  change (match step head with | some (_, n) => some [n] | none => none) = some [next] at hSing
  change (match step head with | some (_, n) => some (n :: tail) | none => _) = some (next :: tail)
  cases h : step head with
  | none => simp [h] at hSing
  | some p => simp [h] at hSing ⊢; exact hSing

private theorem wNestedSacTransfer_head_grant_ok
    {ctx : LedgerState.Context} {tok : Auth.ContractId} {parties : List Auth.ContractId}
    {ttl : UInt32} {st : LedgerState.State} {bals : Auth.ContractId → Int}
    (src dst : Auth.ContractId) (amt : Int)
    {inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    {parents : List (Auth.Frame RuntimeVal)} {post : InvokerAuth.TrackerSet}
    (hCtx : PermissiveCtx (withContractCtx ctx tok) tok ttl)
    (hWf : WellFormedSacToken tok parties ttl st bals)
    (hReentry : LedgerState.reentryDistance st.auth.frames tok = none)
    (hFrames : st.auth.frames = inv :: rest)
    (hIndirect : inv.contract ≠ src) (hTokNeSrc : tok ≠ src)
    (hGrantRoot : Auth.Tree RuntimeVal)
    (hGrantInv : hGrantRoot = .node ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩ [])
    (hTrackers : st.auth.invokerTrackers = ⟨src, ⟨hGrantRoot, [], parents⟩⟩ :: post)
    (hParents : Auth.nearestMatched parents = none)
    (hSrc : src ∈ parties) (hDst : dst ∈ parties) (hNe : src ≠ dst)
    (hNonneg : 0 ≤ amt) (hLe : amt ≤ bals src)
    (hFitsSrc : SacContractBalance.Fits (bals src - amt))
    (hFitsDst : SacContractBalance.Fits (bals dst + amt)) :
    let _curInv : Auth.Invocation RuntimeVal :=
      ⟨tok, "transfer", [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt]⟩
    let finalTrackers :=
      InvokerAuth.expire (⟨src, ⟨hGrantRoot, [[]], parents⟩⟩ :: post)
    ∃ st',
      (nestedSacTransfer ctx tok (.contract src) (.contract dst) amt).run st = (.ok (), st') ∧
      WellFormedSacToken tok parties ttl st' (updateBal bals src dst amt) ∧
      st'.auth = { st.auth with invokerTrackers := finalTrackers } ∧
      st'.contractTtl = st.contractTtl ∧
      st'.signedAuthorization = none ∧
      (∀ slot : SorobanLean.Host.Storage.Slot Auth.ContractId RuntimeVal,
        slot.contract ≠ tok → st'.store slot = st.store slot) := by
  intro curInv finalTrackers
  let entered := LedgerState.pushAuthFrame curInv st
  have hNoSignedE : entered.signedAuthorization = none := by
    simp [entered, LedgerState.pushAuthFrame, hWf.noSigned]
  have hWfE : WellFormedSacToken tok parties ttl entered bals :=
    { noSigned := hNoSignedE, ttlLive := hWf.ttlLive, noRef := hWf.noRef, noRefTtl := hWf.noRefTtl,
      hasAsset := hWf.hasAsset, hasMeta := hWf.hasMeta, hasBal := hWf.hasBal }
  have hEnteredFrames : entered.auth.frames = curInv :: inv :: rest := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hFrames]
  let pushedHead : InvokerAuth.Tracker := ⟨src, ⟨hGrantRoot, [], ⟨curInv, none⟩ :: parents⟩⟩
  let matchedHead : InvokerAuth.Tracker := ⟨src, ⟨hGrantRoot, [[]], ⟨curInv, some []⟩ :: parents⟩⟩
  let enteredSing : LedgerState.State :=
    { entered with auth := { entered.auth with invokerTrackers := [pushedHead] } }
  have hSingAuth := authorize_grant_suffix enteredSing src (withContractCtx ctx tok)
    hNoSignedE hEnteredFrames hIndirect rfl hTokNeSrc (pre := []) (tracker := pushedHead)
    (by simp [enteredSing]) (fun _ ht => by simp at ht) rfl rfl (by simp [pushedHead, hGrantInv]; rfl) rfl hParents
  have hInvF : (inv.isContractCall && inv.contract == src) = false := by
    simp [beq_false_of_ne hIndirect]
  have hCurCallT : curInv.isContractCall = true := by
    simp [curInv, Auth.Invocation.isContractCall, Auth.creationFrameMarker]
  have hTrySing : InvokerAuth.consumeFirst (some tok) src Auth.Args.current [pushedHead] = some [matchedHead] := by
    simp only [StellarAsset.authorize, LedgerState.authorizeAddressOpt, StellarAsset.Address.toStrKey,
      hNoSignedE, enteredSing, SourceAccountAuth.authorizeContract,
      InvokerAuth.tryAuthorize, hEnteredFrames, hInvF, Bool.false_eq_true, ↓reduceIte,
      Auth.Invocation.contractFrame?, hCurCallT, curInv] at hSingAuth
    cases hC : InvokerAuth.consumeFirst (some tok) src Auth.Args.current [pushedHead] with
    | none => simp [hC, Except.map, Except.mapError] at hSingAuth
    | some ts =>
      simp only [hC, Except.map, Except.mapError, Except.ok.injEq] at hSingAuth
      have := congrArg (fun s : LedgerState.State => s.auth.invokerTrackers) hSingAuth
      simpa [matchedHead] using this
  have hEnteredTrackers : entered.auth.invokerTrackers =
      pushedHead :: post.map (fun x => InvokerAuth.Tracker.push x curInv) := by
    simp [entered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hTrackers,
      InvokerAuth.pushTrackers, pushedHead, InvokerAuth.Tracker.push, Auth.Tracker.push]
  have hTryHead : InvokerAuth.consumeFirst (some tok) src Auth.Args.current entered.auth.invokerTrackers =
      some (matchedHead :: post.map (fun x => InvokerAuth.Tracker.push x curInv)) := by
    rw [hEnteredTrackers]
    exact consumeFirst_cons_of_singleton _ pushedHead matchedHead _ hTrySing
  have hAuthE : StellarAsset.authorize entered (.contract src) (some (withContractCtx ctx tok)) =
      Except.ok { entered with auth := { entered.auth with invokerTrackers := matchedHead :: post.map (fun x => InvokerAuth.Tracker.push x curInv) } } := by
    simp only [StellarAsset.authorize, LedgerState.authorizeAddressOpt, StellarAsset.Address.toStrKey,
      hNoSignedE, SourceAccountAuth.authorizeContract,
      InvokerAuth.tryAuthorize, hEnteredFrames, hInvF, Bool.false_eq_true, ↓reduceIte,
      Auth.Invocation.contractFrame?, hCurCallT, curInv, hTryHead, Except.map, Except.mapError]
  obtain ⟨st1, hTr, hWf1, hAuth1, hTtl1, hNoS1, _, hOther1⟩ :=
    stellarTransfer_wellFormed_ok hCtx hWfE hSrc hDst hNe hNonneg hLe hFitsSrc hFitsDst hAuthE
  have hBody : (LedgerState.liftExcept fun s => Except.map (fun x => (RuntimeVal.void, x))
      (StellarAsset.transfer (withContractCtx ctx tok) s (.contract src) (.contract dst) none amt)).run entered =
      (.ok .void, st1) := by
    simp only [LedgerState.liftExcept, ExceptT.run, hTr]; rfl
  have hActiveReentry : LedgerState.reentryDistance st.activeFrames tok = none := by
    simpa [LedgerState.State.activeFrames, hWf.noSigned] using hReentry
  have hCall := ledgerCall_ok hActiveReentry hBody
  have hPopHead : matchedHead.pop = ⟨src, ⟨hGrantRoot, [[]], parents⟩⟩ := by
    simp [matchedHead, InvokerAuth.Tracker.pop, Auth.Tracker.pop]
  have hMapPost : (post.map fun x => x.push curInv).map InvokerAuth.Tracker.pop = post := by
    simp [List.map_map, Function.comp_def, InvokerAuth.Tracker.pop_push]
  have hPopAuth : (LedgerState.popAuthFrame st1).auth = { st.auth with invokerTrackers := finalTrackers } := by
    dsimp only [LedgerState.popAuthFrame, SourceAccountAuth.State.popFrame, entered, LedgerState.pushAuthFrame,
      SourceAccountAuth.State.pushFrame, InvokerAuth.popTrackers] at *
    rw [hAuth1]
    simp only [List.drop_succ_cons, List.drop_zero, List.map_cons, hPopHead, hMapPost, List.map_map,
      Function.comp_def, Auth.Tracker.pop_push, List.map_id', finalTrackers]
  refine ⟨LedgerState.popAuthFrame st1, ?_, ?_, hPopAuth, hTtl1, ?_, hOther1⟩
  · unfold nestedSacTransfer ExceptT.run
    dsimp only
    rw [show [(StellarAsset.Address.contract src).value, (StellarAsset.Address.contract dst).value, StellarAsset.intValue amt] =
        [.contractAddress src, .contractAddress dst, StellarAsset.intValue amt] from rfl, hCall]
  · refine ⟨?_, hWf1.ttlLive, hWf1.noRef, hWf1.noRefTtl, hWf1.hasAsset, hWf1.hasMeta, hWf1.hasBal⟩
    simp [LedgerState.popAuthFrame, hNoS1]
  · simp [LedgerState.popAuthFrame, hNoS1]

private theorem wNestedRequireAuth_ok (baseCtx : LedgerState.Context) (st : LedgerState.State)
    (caller : Auth.ContractId) {cur inv : Auth.Invocation RuntimeVal} {rest : List (Auth.Invocation RuntimeVal)}
    (hNoS : st.signedAuthorization = none)
    (hFrames : st.auth.frames = cur :: inv :: rest)
    (hIsCall : inv.isContractCall = true) (hWho : inv.contract = caller) :
    (nestedRequireAuth baseCtx (.contract caller)).run st = (.ok (), st) := by
  have hReq := requireAuth_direct_invoker ⟨baseCtx, st⟩ caller hNoS hFrames hIsCall hWho
  unfold HostBridge.requireAuth HostBridge.liftHost at hReq
  cases hA : LedgerState.authorizeAddress baseCtx st (StellarAsset.Address.contract caller).toStrKey with
  | error err =>
    simp only [hA, Except.map] at hReq
    exact absurd hReq.symm (by simp)
  | ok st' =>
    simp only [hA, Except.map, ok.injEq] at hReq
    have hStEq : st' = st := congrArg EnvState.state hReq
    subst hStEq
    simp [nestedRequireAuth, ExceptT.run, hA]

private theorem wStorageRemoveOn_ok {Key Value DecodeError : Type}
    (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key)
    (hFp : ∀ slot, env.ctx.storage.footprint slot = some .readWrite) :
    storageRemoveOn env cid codec key =
      ok { env with state := { env.state with store := Storage.updateSlot env.state.store ⟨cid, .persistent, codec.encodeKey key⟩ none } } := by
  unfold storageRemoveOn HostBridge.storageRemove Storage.remove
  have hEnf : Storage.enforce (withContractEnv env cid).ctx.storage ⟨cid, .persistent, codec.encodeKey key⟩ .readWrite = .ok () := by
    simp [Storage.enforce, Storage.Access.permits, withContractEnv, withContractCtx, hFp]
  simp only [Storage.delContractData, Storage.Context.slot, withContractEnv, withContractCtx] at hEnf ⊢
  simp [liftStorageError, HostBridge.liftHost, hEnf, Except.map, Except.mapError]

private theorem wStorageGet_of_valueAt {Key Value DecodeError : Type}
    (env : EnvState) (cid : Auth.ContractId)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key)
    (hFp : ∀ slot, env.ctx.storage.footprint slot = some .readWrite) :
    (env.state.store ⟨cid, .persistent, codec.encodeKey key⟩ = none →
      storageGetOn env cid codec key = ok none) ∧
    (∀ (v : Value) (ttl : Option UInt32),
      env.state.store ⟨cid, .persistent, codec.encodeKey key⟩ = some ⟨codec.encodeValue v, ttl⟩ →
      codec.decodeValue (codec.encodeValue v) = .ok v →
      storageGetOn env cid codec key = ok (some v)) := by
  have hEnfR : Storage.enforce (withContractEnv env cid).ctx.storage ⟨cid, .persistent, codec.encodeKey key⟩ .readOnly = .ok () := by
    simp [Storage.enforce, Storage.Access.permits, withContractEnv, withContractCtx, hFp]
  refine ⟨fun hNone => ?_, fun v ttl hSome hDec => ?_⟩
  · unfold storageGetOn HostBridge.storageGet Storage.get Storage.has
    simp only [withContractEnv, withContractCtx, SorobanLean.Host.Storage.has_contract_data_spec, Storage.Context.slot] at hEnfR ⊢
    simp [hEnfR, Storage.valueAt, hNone, Except.map]
  · unfold storageGetOn HostBridge.storageGet Storage.get Storage.has Storage.getContractData
    simp only [withContractEnv, withContractCtx, SorobanLean.Host.Storage.has_contract_data_spec, Storage.Context.slot] at hEnfR ⊢
    simp [hEnfR, Storage.valueAt, hSome, hDec, Except.map, Except.mapError]

private theorem wStorageSetOn_sets {Key Value DecodeError : Type}
    {env next : EnvState} {cid : Auth.ContractId}
    {codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError} {key : Key} {val : Value}
    (hSet : storageSetOn env cid codec key val = ok next) :
    ∃ ttl, next.state.store ⟨cid, .persistent, codec.encodeKey key⟩ = some ⟨codec.encodeValue val, ttl⟩ := by
  unfold storageSetOn HostBridge.storageSet Storage.set Storage.putContractData at hSet
  obtain ⟨mid, hMid, hFin⟩ := result_bind_ok hSet
  dsimp only [withContractEnv, withContractCtx, Storage.Context.slot] at hMid hFin
  cases hEnf : Storage.enforce
      { currentContract := cid, footprint := env.ctx.storage.footprint,
        temporaryMinLiveUntil := env.ctx.storage.temporaryMinLiveUntil,
        persistentMinLiveUntil := env.ctx.storage.persistentMinLiveUntil }
      ⟨cid, .persistent, codec.encodeKey key⟩ .readWrite with
  | error err =>
    simp only [liftStorageError, HostBridge.liftHost, hEnf, Bind.bind, Except.bind,
      Except.map, Except.mapError] at hMid
    exact absurd hMid.symm (by simp)
  | ok u =>
    simp only [liftStorageError, HostBridge.liftHost, hEnf, Bind.bind, Except.bind, Pure.pure, Except.pure,
      Except.map, Except.mapError, ok.injEq] at hMid hFin
    rw [← hFin, ← hMid]
    simp only [Storage.updateSlot, ite_true]
    exact ⟨_, rfl⟩

private theorem wStorageSet_preserves_sac {tok cid : Auth.ContractId} {parties : List Auth.ContractId}
    {ttl : UInt32} {st0 st1 : LedgerState.State} {bals : Auth.ContractId → Int}
    (hWf : WellFormedSacToken tok parties ttl st0 bals)
    (hNoS : st1.signedAuthorization = none) (hTtl : st1.contractTtl = st0.contractTtl)
    (hTokNe : tok ≠ cid)
    {k : RuntimeVal} (hNotExec : ∀ ref, k ≠ .executableTag ref)
    (hOther : ∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
      slot ≠ ⟨cid, .persistent, k⟩ → st1.store slot = st0.store slot) :
    WellFormedSacToken tok parties ttl st1 bals := by
  refine hWf.of_other_contract_store hNoS hTtl (fun c ref => ?_) (fun slot hS => ?_)
  · have hNe : (⟨c, .persistent, .executableTag ref⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠ ⟨cid, .persistent, k⟩ := by
      intro hEq; injection hEq with _ _ hK; exact hNotExec ref hK.symm
    rw [hOther _ hNe]; exact hWf.noRef c ref
  · have hNe : slot ≠ ⟨cid, .persistent, k⟩ := fun h => hTokNe (by rw [← hS, h])
    exact hOther slot hNe

/-- Witness 8: upgraded `swapAggregatorReserveExecute` + `swapSweepBalanceFlow` + `swapClaimFeeBucketFlow`
(`.admin` + `.referral 7` + idempotent re-claim) with co-mingled reserve isolation (`sacBal ≥ ReservedTotal`). -/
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
  have hWfA0 := wStore_wellFormed wTokA (Or.inl rfl) env0.state rfl rfl rfl
  have hWfB0 := wStore_wellFormed wTokB (Or.inr rfl) env0.state rfl rfl rfl
  let swapInv : Auth.Invocation RuntimeVal :=
    ⟨wSwap, "execute_strategy", [StellarAsset.intValue 2000, StellarAsset.intValue 1900]⟩
  let swapEntered := LedgerState.pushAuthFrame swapInv env0.state
  have hSwNoS : swapEntered.signedAuthorization = none := by simp [swapEntered, LedgerState.pushAuthFrame, env0]
  have hSwFrames : swapEntered.auth.frames = swapInv :: ⟨wUser, "exec", []⟩ :: [⟨wUser, "root", []⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, env0, auth0]
  have hSwAuth : (nestedRequireAuth env0.ctx (.contract wUser)).run swapEntered = (.ok (), swapEntered) :=
    wNestedRequireAuth_ok env0.ctx swapEntered wUser hSwNoS hSwFrames
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hSwWfA0 : WellFormedSacToken wTokA wAddrs.allParties 600000 swapEntered wInitBal := by
    simpa [swapEntered, LedgerState.pushAuthFrame, env0] using hWfA0.withAuth (env0.state.auth.pushFrame swapInv)
  have hSwWfB0 : WellFormedSacToken wTokB wAddrs.allParties 600000 swapEntered wInitBal := by
    simpa [swapEntered, LedgerState.pushAuthFrame, env0] using hWfB0.withAuth (env0.state.auth.pushFrame swapInv)
  have hSwTrackers : swapEntered.auth.invokerTrackers =
      ⟨wUser, ⟨wTransferGrant wTokA wUser wSwap 2000, [], [⟨swapInv, none⟩]⟩⟩ ::
        [⟨wPool, ⟨wTransferGrant wTokB wPool wSwap 2000, [], [⟨swapInv, none⟩]⟩⟩] := by
    simp [swapEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, env0, auth0,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.Tracker.start]
  obtain ⟨sw1, hSw1, hSw1WfA, hSw1Auth, hSw1Ttl, hSw1NoS, hSw1Other⟩ :=
    wNestedSacTransfer_head_grant_ok wUser wSwap 2000 (wCtx_permissive wCtrl wTokA) hSwWfA0
      (by rw [hSwFrames]; rfl) hSwFrames (by decide) (by decide)
      (wTransferGrant wTokA wUser wSwap 2000) rfl hSwTrackers rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSw1WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw1 wInitBal :=
    (hSwWfB0.withAuth sw1.auth).of_other_contract_store hSw1NoS hSw1Ttl hSw1WfA.noRef fun s hS => hSw1Other s (by rw [hS]; decide)
  have hSw1Exp : InvokerAuth.expire sw1.auth.invokerTrackers = sw1.auth.invokerTrackers := by
    rw [hSw1Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending]
  have hSw1Frames : sw1.auth.frames = swapInv :: ⟨wUser, "exec", []⟩ :: [⟨wUser, "root", []⟩] := by
    rw [hSw1Auth]; exact hSwFrames
  obtain ⟨sw2, hSw2, hSw2WfA, hSw2Auth, hSw2Ttl, hSw2NoS, hSw2Other⟩ :=
    nestedSacTransfer_direct_ok (ctx := env0.ctx) wSwap wPool 2000 (wCtx_permissive wCtrl wTokA) hSw1WfA
      (by rw [hSw1Frames]; rfl) hSw1Frames (by decide) rfl hSw1Exp
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSw2WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw2 wInitBal :=
    (hSw1WfB.withAuth sw2.auth).of_other_contract_store hSw2NoS hSw2Ttl hSw2WfA.noRef fun s hS => hSw2Other s (by rw [hS]; decide)
  have hSw2Frames : sw2.auth.frames = swapInv :: ⟨wUser, "exec", []⟩ :: [⟨wUser, "root", []⟩] := by
    rw [hSw2Auth]; exact hSw1Frames
  have hSw2Trackers : sw2.auth.invokerTrackers =
      [⟨wUser, ⟨wTransferGrant wTokA wUser wSwap 2000, [[]], [⟨swapInv, none⟩]⟩⟩] ++
        [⟨wPool, ⟨wTransferGrant wTokB wPool wSwap 2000, [], [⟨swapInv, none⟩]⟩⟩] := by
    rw [hSw2Auth, hSw1Auth]; rfl
  obtain ⟨sw3, hSw3, hSw3WfB, hSw3Auth, hSw3Ttl, hSw3NoS, hSw3Other⟩ :=
    nestedSacTransfer_grant_ok (ctx := env0.ctx) wPool wSwap 2000 (wCtx_permissive wCtrl wTokB) hSw2WfB
      (by rw [hSw2Frames]; rfl) hSw2Frames (by decide) (by decide)
      (wTransferGrant wTokB wPool wSwap 2000) rfl hSw2Trackers
      (fun t ht => by simp at ht; subst ht; decide) rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSw4 := nestedStorageSet_ok env0.ctx sw3 wSwap swapFeeCodec wTokB 10 (fun _ => rfl)
  set sw4Store := Storage.updateSlot sw3.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩
    (some ⟨swapFeeCodec.encodeValue 10, match sw3.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ with
      | some prev => prev.liveUntilLedger | none => (withContractCtx env0.ctx wSwap).storage.ttlForNewEntry .persistent⟩)
  let sw4 : LedgerState.State := { sw3 with store := sw4Store }
  have hSw5 := nestedStorageSet_ok env0.ctx sw4 wSwap swapReferralFeeCodec (7, wTokB) 5 (fun _ => rfl)
  set sw5Store := Storage.updateSlot sw4.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩
    (some ⟨swapReferralFeeCodec.encodeValue 5, match sw4.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ with
      | some prev => prev.liveUntilLedger | none => (withContractCtx env0.ctx wSwap).storage.ttlForNewEntry .persistent⟩)
  let sw5 : LedgerState.State := { sw4 with store := sw5Store }
  have hSw6 := nestedStorageSet_ok env0.ctx sw5 wSwap swapReservedTotalCodec wTokB 15 (fun _ => rfl)
  set sw6Store := Storage.updateSlot sw5.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩
    (some ⟨swapReservedTotalCodec.encodeValue 15, match sw5.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ with
      | some prev => prev.liveUntilLedger | none => (withContractCtx env0.ctx wSwap).storage.ttlForNewEntry .persistent⟩)
  let sw6 : LedgerState.State := { sw5 with store := sw6Store }
  have hSw4WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw4 (updateBal wInitBal wPool wSwap 2000) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapFeeCodec.encodeKey wTokB) hSw3WfB hSw3NoS rfl (by decide)
      (fun _ h => by simp [swapFeeCodec] at h) (fun slot hNe => by simp only [sw4, sw4Store, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  have hSw5WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw5 (updateBal wInitBal wPool wSwap 2000) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapReferralFeeCodec.encodeKey (7, wTokB)) hSw4WfB hSw3NoS rfl (by decide)
      (fun _ h => by simp [swapReferralFeeCodec] at h) (fun slot hNe => by simp only [sw5, sw5Store, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  have hSw6WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 sw6 (updateBal wInitBal wPool wSwap 2000) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapReservedTotalCodec.encodeKey wTokB) hSw5WfB hSw3NoS rfl (by decide)
      (fun _ h => by simp [swapReservedTotalCodec] at h) (fun slot hNe => by simp only [sw6, sw6Store, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  have hSw6Exp : InvokerAuth.expire sw6.auth.invokerTrackers = sw6.auth.invokerTrackers := by
    change InvokerAuth.expire sw3.auth.invokerTrackers = sw3.auth.invokerTrackers
    rw [hSw3Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending]
  have hSw6Frames : sw6.auth.frames = swapInv :: ⟨wUser, "exec", []⟩ :: [⟨wUser, "root", []⟩] := by
    change sw3.auth.frames = _; rw [hSw3Auth]; exact hSw2Frames
  obtain ⟨sw7, hSw7, hSw7WfB, hSw7Auth, hSw7Ttl, hSw7NoS, hSw7Other⟩ :=
    nestedSacTransfer_direct_ok (ctx := env0.ctx) wSwap wUser 1985 (wCtx_permissive wCtrl wTokB) hSw6WfB
      (by rw [hSw6Frames]; rfl) hSw6Frames (by decide) rfl hSw6Exp
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let sw8 : LedgerState.State :=
    { sw7 with events := Events.record sw7.events wSwap [.symbol "swap".toUTF8] (StellarAsset.intValue 1985) }
  have hBalIn0 : sacBalOf wTokA swapEntered.store wSwap = 50000 := by
    simpa [swapEntered, LedgerState.pushAuthFrame, env0, wInitBal, wUser, wPool, wSwap] using
      wStore_sacBal_tok wTokA (Or.inl rfl) wSwap (Or.inr (Or.inr (Or.inr (Or.inl rfl))))
  have hBalIn1 : sacBalOf wTokA sw1.store wSwap = 52000 := by
    have hE := (nestedSacTransfer_balance_effect hSw1).2.2 (by decide)
    rw [hE.2.1, hBalIn0]; decide
  have hBalIn2 : sacBalOf wTokA sw2.store wSwap = 50000 := by
    have hE := (nestedSacTransfer_balance_effect hSw2).2.2 (by decide)
    rw [hE.1, hBalIn1]; decide
  have hBalIn3 : sacBalOf wTokA sw3.store wSwap = 50000 := by
    rw [sacBalOf_eq_of_slot_eq (hSw3Other _ (by decide)), hBalIn2]
  have hBalOut2 : sacBalOf wTokB sw2.store wSwap = 50000 := by
    rw [sacBalOf_eq_of_slot_eq (hSw2Other _ (by decide)), sacBalOf_eq_of_slot_eq (hSw1Other _ (by decide))]
    simpa [swapEntered, LedgerState.pushAuthFrame, env0, wInitBal, wUser, wPool, wSwap] using
      wStore_sacBal_tok wTokB (Or.inr rfl) wSwap (Or.inr (Or.inr (Or.inr (Or.inl rfl))))
  have hBalOut3 : sacBalOf wTokB sw3.store wSwap = 52000 := by
    have hE := (nestedSacTransfer_balance_effect hSw3).2.2 (by decide)
    rw [hE.2.1, hBalOut2]; decide
  have hFee10 : swapFeeAmount 2000 50 = 10 := by unfold swapFeeAmount BPS; decide
  have hFee5 : swapFeeAmount 2000 25 = 5 := by unfold swapFeeAmount BPS; decide
  have hBody : (mockSwapAggregatorBody wAddrs env0.ctx req).run swapEntered =
      (.ok (StellarAsset.intValue 1985), sw8) := by
    unfold mockSwapAggregatorBody mockSwapAggregatorReserveBody requireHostCond
    have hTokNe : decide (req.tokenIn ≠ req.tokenOut) = true := by unfold req wTokA wTokB; decide
    have hPosOk : decide (0 < req.amountIn ∧ 0 < req.minOut ∧ 0 < req.amountOut) = true := by unfold req; decide
    have hCapOk : decide (req.feeBps + req.referralFeeBps ≤ SWAP_FEE_CAP) = true := by unfold req SWAP_FEE_CAP; decide
    have hVenOk : decide (req.venueId ≠ wAddrs.swapAggregatorId ∧ req.venueId ≠ req.trader ∧
        req.venueId ≠ req.recipient ∧ req.trader ≠ wAddrs.swapAggregatorId ∧ req.recipient ≠ wAddrs.swapAggregatorId) = true := by
      unfold req wAddrs; decide
    simp only [hTokNe, hPosOk, hCapOk, hVenOk, ite_true, ↓reduceIte,
      Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, StateT.pure, Pure.pure, ExceptT.pure]
    simp only [ite_true, req, wAddrs, ExceptT.run, ExceptT.mk, StateT.bind, StateT.pure, Pure.pure, ExceptT.pure, Bind.bind]
    rw [show nestedRequireAuth env0.ctx (.contract wUser) swapEntered = (.ok (), swapEntered) from hSwAuth]
    simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure, getHostState]
    rw [show nestedSacTransfer env0.ctx wTokA (.contract wUser) (.contract wSwap) 2000 swapEntered = (.ok (), sw1) from hSw1]
    simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure, getHostState]
    have hBalOut1 : sacBalOf wTokB sw1.store wSwap = 50000 := by
      rw [← hBalOut2, sacBalOf_eq_of_slot_eq (hSw2Other _ (by decide))]
    have hIteBool : ∀ {α : Type} (b : Bool) (a c : α), b = true → (if b = true then a else c) = a :=
      fun _ _ _ hb => by rw [hb]; rfl
    rw [hIteBool]
    · simp only [StateT.pure, Pure.pure, StateT.bind, ExceptT.bindCont, Bind.bind, ExceptT.pure]
      rw [show nestedSacTransfer env0.ctx wTokA (.contract wSwap) (.contract wPool) 2000 sw1 = (.ok (), sw2) from hSw2]
      simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure]
      rw [show nestedSacTransfer env0.ctx wTokB (.contract wPool) (.contract wSwap) 2000 sw2 = (.ok (), sw3) from hSw3]
      simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure, getHostState]
      rw [hIteBool]
      · simp only [StateT.pure, Pure.pure, StateT.bind, ExceptT.bindCont, Bind.bind, ExceptT.pure]
        have hRecEq : sacBalOf wTokB sw3.store wSwap - sacBalOf wTokB sw1.store wSwap = 2000 := by
          rw [hBalOut3, hBalOut1]; decide
        simp only [hRecEq, hFee10, hFee5, show (7 : Nat) ≠ 0 by decide, ↓reduceIte,
          show ((10 : Int) > 0) ↔ True by decide, show ((5 : Int) > 0) ↔ True by decide,
          show ((10 : Int) + 5 > 0) ↔ True by decide, ite_true,
          show (0 : Int) + 10 = 10 by decide, show (0 : Int) + 5 = 5 by decide,
          show (0 : Int) + (10 + 5) = 15 by decide, show (2000 : Int) - (10 + 5) = 1985 by decide]
        rw [show nestedStorageSet env0.ctx wSwap swapFeeCodec wTokB 10 sw3 = (.ok (), sw4) from hSw4]
        simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure]
        rw [show nestedStorageSet env0.ctx wSwap swapReferralFeeCodec (7, wTokB) 5 sw4 = (.ok (), sw5) from hSw5]
        simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure]
        rw [show nestedStorageSet env0.ctx wSwap swapReservedTotalCodec wTokB 15 sw5 = (.ok (), sw6) from hSw6]
        rw [hIteBool]
        · simp only [Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, ExceptT.pure]
          rw [show nestedSacTransfer env0.ctx wTokB (.contract wSwap) (.contract wUser) 1985 sw6 = (.ok (), sw7) from hSw7]
          simp [sw8, nestedEmitEvent, Bind.bind, StateT.bind, ExceptT.bindCont, StateT.pure, Pure.pure, Events.record]
        · exact @decide_eq_true _ _ (by decide)
      · exact @decide_eq_true _ _ (by rw [hBalIn1, hBalIn3, hBalOut3, hBalOut1]; decide)
    · exact @decide_eq_true _ _ (by rw [hBalIn1, hBalIn0]; decide)
  have hSwapCall := ledgerCall_ok (by simp [LedgerState.State.activeFrames, env0, auth0]; rfl) hBody
  let env1 : EnvState := { env0 with state := LedgerState.popAuthFrame sw8 }
  have hExec : swapAggregatorReserveExecute wAddrs env0 req = ok ((10, 5, 1985), env1) := by
    unfold swapAggregatorReserveExecute HostBridge.invokeContract HostBridge.liftHost
    have hC : decide (0 < ({ req with coMingleReserves := true } : SwapRequest).amountIn ∧
        0 < ({ req with coMingleReserves := true } : SwapRequest).minOut ∧
        0 < ({ req with coMingleReserves := true } : SwapRequest).amountOut ∧
        ({ req with coMingleReserves := true } : SwapRequest).feeBps +
          ({ req with coMingleReserves := true } : SwapRequest).referralFeeBps ≤ SWAP_FEE_CAP ∧
        ({ req with coMingleReserves := true } : SwapRequest).tokenIn ≠
          ({ req with coMingleReserves := true } : SwapRequest).tokenOut ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠ wAddrs.swapAggregatorId ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠
          ({ req with coMingleReserves := true } : SwapRequest).trader ∧
        ({ req with coMingleReserves := true } : SwapRequest).venueId ≠
          ({ req with coMingleReserves := true } : SwapRequest).recipient ∧
        ({ req with coMingleReserves := true } : SwapRequest).trader ≠ wAddrs.swapAggregatorId ∧
        ({ req with coMingleReserves := true } : SwapRequest).recipient ≠ wAddrs.swapAggregatorId) = true := by
      unfold req wAddrs SWAP_FEE_CAP; decide
    dsimp only
    rw [hC, requireCond_true, bind_ok]
    rw [show LedgerState.call .prohibited wAddrs.swapAggregatorId "execute_strategy"
        [StellarAsset.intValue ({ req with coMingleReserves := true } : SwapRequest).amountIn,
          StellarAsset.intValue ({ req with coMingleReserves := true } : SwapRequest).minOut]
        (mockSwapAggregatorBody wAddrs env0.ctx { req with coMingleReserves := true }) env0.state =
        (.ok (StellarAsset.intValue 1985), LedgerState.popAuthFrame sw8) from by simpa [req, wAddrs] using hSwapCall]
    simp only [Except.map, bind_ok]
    simp [req, hFee10, hFee5, env1]
  have hBalSw1 : sacBalOf wTokB env1.state.store wSwap = 50015 := by
    have hE := (nestedSacTransfer_balance_effect hSw7).2.2 (by decide)
    change sacBalOf wTokB sw7.store wSwap = 50015
    rw [hE.1]; change sacBalOf wTokB sw6.store wSwap - 1985 = 50015
    have hS6 : sw6.store ⟨wTokB, .persistent, SacContractBalance.key wSwap⟩ =
        sw3.store ⟨wTokB, .persistent, SacContractBalance.key wSwap⟩ := by
      dsimp only [sw6, sw6Store, sw5, sw5Store, sw4, sw4Store, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide)),
        ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide)),
        ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide))]
    rw [sacBalOf_eq_of_slot_eq hS6, hBalOut3]; decide
  obtain ⟨ttlRes1, hRes1⟩ : ∃ ttl, env1.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ =
      some ⟨swapReservedTotalCodec.encodeValue 15, ttl⟩ := by
    have h7 : sw7.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ =
        sw6.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ :=
      hSw7Other _ (by decide)
    dsimp only [env1, LedgerState.popAuthFrame]
    rw [h7]; simp only [sw6, sw6Store, Storage.updateSlot, ↓reduceIte]; exact ⟨_, rfl⟩
  obtain ⟨ttlAdm1, hAdm1⟩ : ∃ ttl, env1.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ =
      some ⟨swapFeeCodec.encodeValue 10, ttl⟩ := by
    have h7 : sw7.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ =
        sw6.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ := hSw7Other _ (by decide)
    have h65 : sw6.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ =
        sw4.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ := by
      dsimp only [sw6, sw6Store, sw5, sw5Store, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => by injection h with _ _ hK; exact False.elim (swapFeeCodec_ne_reservedTotal hK)),
        ite_eq_right_iff.mpr (fun h => by injection h with _ _ hK; exact False.elim (swapFeeCodec_ne_referralFee hK))]
    dsimp only [env1, LedgerState.popAuthFrame]
    rw [h7, h65]; simp only [sw4, sw4Store, Storage.updateSlot, ↓reduceIte]; exact ⟨_, rfl⟩
  obtain ⟨ttlRef1, hRef1⟩ : ∃ ttl, env1.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ =
      some ⟨swapReferralFeeCodec.encodeValue 5, ttl⟩ := by
    have h7 : sw7.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ =
        sw6.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ := hSw7Other _ (by decide)
    have h6 : sw6.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ =
        sw5.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ := by
      dsimp only [sw6, sw6Store, Storage.updateSlot]
      exact ite_eq_right_iff.mpr (by intro h; injection h with _ _ hK; simp [swapReservedTotalCodec, swapReferralFeeCodec] at hK)
    dsimp only [env1, LedgerState.popAuthFrame]
    rw [h7, h6]; simp only [sw5, sw5Store, Storage.updateSlot, ↓reduceIte]; exact ⟨_, rfl⟩
  have hGetRes1 : storageGetOn env1 wSwap swapReservedTotalCodec wTokB = ok (some 15) :=
    (wStorageGet_of_valueAt env1 wSwap swapReservedTotalCodec wTokB (fun _ => rfl)).2 15 _ hRes1 (by simp [swapReservedTotalCodec])
  let env2 : EnvState := { env1 with ctx := wCtx wSwap, state := { env1.state with auth := wAuthWithGrants wSwap wUser "admin_ops" [] } }
  have hEnv2NoS : env2.state.signedAuthorization = none := by
    simpa [env2, env1, LedgerState.popAuthFrame, sw8] using hSw7NoS
  have hEnv2WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env2.state
      (updateBal (updateBal wInitBal wPool wSwap 2000) wSwap wUser 1985) :=
    ⟨hEnv2NoS, hSw7WfB.ttlLive, hSw7WfB.noRef, hSw7WfB.noRefTtl, hSw7WfB.hasAsset, hSw7WfB.hasMeta, hSw7WfB.hasBal⟩
  have hAuth2 : HostBridge.requireAuth env2 (.contract wUser) = ok env2 :=
    requireAuth_direct_invoker env2 wUser hEnv2NoS rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hGetRes2 : storageGetOn env2 wSwap swapReservedTotalCodec wTokB = ok (some 15) :=
    (wStorageGet_of_valueAt env2 wSwap swapReservedTotalCodec wTokB (fun _ => rfl)).2 15 _ hRes1 (by simp [swapReservedTotalCodec])
  obtain ⟨env3, hSwTr, hSw3Ctx, hEnv3WfB, hEnv3Auth, hEnv3Ttl, hEnv3NoS, hEnv3Other⟩ :=
    sacTransferOn_direct_ok wSwap wFeeR 50000 (wCtx_permissive wSwap wTokB) hEnv2WfB
      rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by simp [env2, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire, InvokerAuth.Tracker.pending])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSweep : swapSweepBalanceFlow wAddrs (.contract wUser) env2 wTokB wFeeR = ok (50000, env3) := by
    unfold swapSweepBalanceFlow
    have hBal2 : sacBalOf wTokB env2.state.store wSwap = 50015 := hBalSw1
    rw [hAuth2, bind_ok]
    rw [show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true from @decide_eq_true _ _ (by unfold wAddrs; decide),
      requireCond_true, bind_ok]
    simp only [wAddrs, hGetRes2, Option.getD_some, bind_ok]
    rw [show decide ((0 : Int) ≤ 15) = true from @decide_eq_true _ _ (by decide), requireCond_true, bind_ok]
    simp only [hBal2, show ((50015 : Int) > 15) ↔ True by decide, ite_true,
      show (50015 : Int) - 15 = 50000 by decide, hSwTr, bind_ok]
  have hBalSw3 : sacBalOf wTokB env3.state.store wSwap = 15 := by
    have hE := (sacTransferOn_balance_effect hSwTr).2.2 (by decide)
    rw [hE.1, hBalSw1]; decide
  have hAuth3 : HostBridge.requireAuth env3 (.contract wUser) = ok env3 :=
    requireAuth_direct_invoker env3 wUser hEnv3NoS (by rw [hEnv3Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hAdm3 : env3.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ =
      some ⟨swapFeeCodec.encodeValue 10, ttlAdm1⟩ := by rw [hEnv3Other _ (by decide)]; exact hAdm1
  have hRes3 : env3.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ =
      some ⟨swapReservedTotalCodec.encodeValue 15, ttlRes1⟩ := by rw [hEnv3Other _ (by decide)]; exact hRes1
  have hRef3 : env3.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ =
      some ⟨swapReferralFeeCodec.encodeValue 5, ttlRef1⟩ := by rw [hEnv3Other _ (by decide)]; exact hRef1
  have hGetAdm3 : storageGetOn env3 wSwap swapFeeCodec wTokB = ok (some 10) :=
    (wStorageGet_of_valueAt env3 wSwap swapFeeCodec wTokB (by rw [hSw3Ctx]; exact fun _ => rfl)).2 10 _ hAdm3 (by simp [swapFeeCodec])
  have hGetRes3 : storageGetOn env3 wSwap swapReservedTotalCodec wTokB = ok (some 15) :=
    (wStorageGet_of_valueAt env3 wSwap swapReservedTotalCodec wTokB (by rw [hSw3Ctx]; exact fun _ => rfl)).2 15 _ hRes3 (by simp [swapReservedTotalCodec])
  have hRemAdm := wStorageRemoveOn_ok env3 wSwap swapFeeCodec wTokB (by rw [hSw3Ctx]; exact fun _ => rfl)
  set env3a := { env3 with state := { env3.state with store := Storage.updateSlot env3.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ none } }
  obtain ⟨env3b, hSetRes3b, h3bCtx, h3bAuth, h3bTtl, h3bNoS, h3bOther⟩ :=
    storageSetOn_ok env3a wSwap swapReservedTotalCodec wTokB 5
      (by change ∀ s, env3.ctx.storage.footprint s = _; rw [hSw3Ctx]; exact fun _ => rfl)
  have h3aWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env3a.state
      (updateBal (updateBal (updateBal wInitBal wPool wSwap 2000) wSwap wUser 1985) wSwap wFeeR 50000) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapFeeCodec.encodeKey wTokB) hEnv3WfB hEnv3NoS rfl (by decide)
      (fun _ h => by simp [swapFeeCodec] at h) (fun slot hNe => by simp only [env3a, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  have h3bWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env3b.state
      (updateBal (updateBal (updateBal wInitBal wPool wSwap 2000) wSwap wUser 1985) wSwap wFeeR 50000) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapReservedTotalCodec.encodeKey wTokB) h3aWfB (h3bNoS.trans hEnv3NoS) h3bTtl (by decide)
      (fun _ h => by simp [swapReservedTotalCodec] at h) h3bOther
  obtain ⟨env4, hTr4, h4Ctx, hEnv4WfB, hEnv4Auth, hEnv4Ttl, hEnv4NoS, hEnv4Other⟩ :=
    sacTransferOn_direct_ok wSwap wFeeR 10 (by rw [h3bCtx, hSw3Ctx]; exact wCtx_permissive wSwap wTokB) h3bWfB
      (by rw [h3bAuth, hEnv3Auth]; rfl) (by rw [h3bAuth, hEnv3Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by rw [h3bAuth, hEnv3Auth]; simp [env2, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hClaimAdm : swapClaimFeeBucketFlow wAddrs (.contract wUser) env3 .admin wTokB wFeeR = ok (10, env4) := by
    unfold swapClaimFeeBucketFlow
    rw [hAuth3, bind_ok]
    rw [show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true from @decide_eq_true _ _ (by unfold wAddrs; decide),
      requireCond_true, bind_ok]
    simp only [wAddrs, hGetAdm3, Option.getD_some, bind_ok]
    simp only [show ((10 : Int) > 0) ↔ True by decide, ite_true, hGetRes3, Option.getD_some, bind_ok]
    rw [show decide ((10 : Int) ≤ 15) = true from @decide_eq_true _ _ (by decide), requireCond_true, bind_ok]
    rw [hRemAdm, bind_ok]
    simp only [show (15 : Int) - 10 = 5 by decide, show ((5 : Int) = 0) ↔ False by decide, ite_false]
    rw [hSetRes3b, bind_ok, hTr4, bind_ok]
  have hBalSw4 : sacBalOf wTokB env4.state.store wSwap = 5 := by
    have hE := (sacTransferOn_balance_effect hTr4).2.2 (by decide)
    have hB3b : sacBalOf wTokB env3b.state.store wSwap = sacBalOf wTokB env3.state.store wSwap := by
      rw [sacBalOf_eq_of_slot_eq (h3bOther _ (by decide))]
      dsimp only [env3a, sacBalOf, Storage.valueAt, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide))]
    rw [hE.1, hB3b, hBalSw3]; decide
  have hAuth4 : HostBridge.requireAuth env4 (.contract wUser) = ok env4 :=
    requireAuth_direct_invoker env4 wUser hEnv4NoS (by rw [hEnv4Auth, h3bAuth, hEnv3Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hRef4 : env4.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ =
      some ⟨swapReferralFeeCodec.encodeValue 5, ttlRef1⟩ := by
    rw [hEnv4Other _ (by decide), h3bOther _ (by simp [swapReferralFeeCodec, swapReservedTotalCodec])]
    dsimp only [env3a, Storage.updateSlot]
    rw [ite_eq_right_iff.mpr (fun h => by injection h with _ _ hK; exact False.elim (swapFeeCodec_ne_referralFee hK.symm))]
    exact hRef3
  obtain ⟨ttlRes3b, hRes3b⟩ := wStorageSetOn_sets hSetRes3b
  have hRes4 : env4.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ =
      some ⟨swapReservedTotalCodec.encodeValue 5, ttlRes3b⟩ := by
    rw [hEnv4Other _ (by decide)]; exact hRes3b
  have hGetRef4 : storageGetOn env4 wSwap swapReferralFeeCodec (7, wTokB) = ok (some 5) :=
    (wStorageGet_of_valueAt env4 wSwap swapReferralFeeCodec (7, wTokB)
      (by rw [h4Ctx, h3bCtx, hSw3Ctx]; exact fun _ => rfl)).2 5 _ hRef4 (by simp [swapReferralFeeCodec])
  have hGetRes4 : storageGetOn env4 wSwap swapReservedTotalCodec wTokB = ok (some 5) :=
    (wStorageGet_of_valueAt env4 wSwap swapReservedTotalCodec wTokB
      (by rw [h4Ctx, h3bCtx, hSw3Ctx]; exact fun _ => rfl)).2 5 _ hRes4 (by simp [swapReservedTotalCodec])
  have hRemRef := wStorageRemoveOn_ok env4 wSwap swapReferralFeeCodec (7, wTokB)
    (by rw [h4Ctx, h3bCtx, hSw3Ctx]; exact fun _ => rfl)
  let st4aStore := Storage.updateSlot env4.state.store ⟨wSwap, .persistent, swapReferralFeeCodec.encodeKey (7, wTokB)⟩ none
  set env4a : EnvState := { env4 with state := { env4.state with store := st4aStore } }
  have hRemRes := wStorageRemoveOn_ok env4a wSwap swapReservedTotalCodec wTokB
    (by rw [h4Ctx, h3bCtx, hSw3Ctx]; exact fun _ => rfl)
  let st4bStore := Storage.updateSlot env4a.state.store ⟨wSwap, .persistent, swapReservedTotalCodec.encodeKey wTokB⟩ none
  set env4b : EnvState := { env4a with state := { env4a.state with store := st4bStore } }
  have h4aWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env4a.state
      (updateBal (updateBal (updateBal (updateBal wInitBal wPool wSwap 2000) wSwap wUser 1985) wSwap wFeeR 50000) wSwap wFeeR 10) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapReferralFeeCodec.encodeKey (7, wTokB)) hEnv4WfB hEnv4NoS rfl (by decide)
      (fun _ h => by simp [swapReferralFeeCodec] at h) (fun slot hNe => by simp only [env4a, st4aStore, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  have h4bWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env4b.state
      (updateBal (updateBal (updateBal (updateBal wInitBal wPool wSwap 2000) wSwap wUser 1985) wSwap wFeeR 50000) wSwap wFeeR 10) :=
    wStorageSet_preserves_sac (cid := wSwap) (k := swapReservedTotalCodec.encodeKey wTokB) h4aWfB hEnv4NoS rfl (by decide)
      (fun _ h => by simp [swapReservedTotalCodec] at h) (fun slot hNe => by simp only [env4b, st4bStore, Storage.updateSlot]; exact ite_eq_right_iff.mpr fun h => absurd h hNe)
  obtain ⟨env5, hTr5, h5Ctx, _, hEnv5Auth, _, hEnv5NoS, hEnv5Other⟩ :=
    sacTransferOn_direct_ok wSwap wFeeR 5 (by rw [h4Ctx, h3bCtx, hSw3Ctx]; exact wCtx_permissive wSwap wTokB) h4bWfB
      (by rw [hEnv4Auth, h3bAuth, hEnv3Auth]; rfl) (by rw [hEnv4Auth, h3bAuth, hEnv3Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
      (by rw [hEnv4Auth, h3bAuth, hEnv3Auth]; simp [env2, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hClaimRef : swapClaimFeeBucketFlow wAddrs (.contract wUser) env4 (.referral 7) wTokB wFeeR = ok (5, env5) := by
    unfold swapClaimFeeBucketFlow
    rw [hAuth4, bind_ok]
    rw [show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true from @decide_eq_true _ _ (by unfold wAddrs; decide),
      requireCond_true, bind_ok]
    simp only [wAddrs, hGetRef4, Option.getD_some, bind_ok]
    simp only [show ((5 : Int) > 0) ↔ True by decide, ite_true, hGetRes4, Option.getD_some, bind_ok]
    rw [show decide ((5 : Int) ≤ 5) = true from @decide_eq_true _ _ (by decide), requireCond_true, bind_ok]
    rw [hRemRef, bind_ok]
    simp only [show ((5 : Int) - 5 = 0) ↔ True by decide, ite_true, hRemRes, bind_ok, hTr5, bind_ok]
  have hBalSw5 : sacBalOf wTokB env5.state.store wSwap = 0 := by
    have hE := (sacTransferOn_balance_effect hTr5).2.2 (by decide)
    have hB4b : sacBalOf wTokB env4b.state.store wSwap = sacBalOf wTokB env4.state.store wSwap := by
      dsimp only [env4b, st4bStore, env4a, st4aStore, sacBalOf, Storage.valueAt, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide)),
        ite_eq_right_iff.mpr (by intro h; injection h with hC; exact absurd hC (by decide))]
    rw [hE.1, hB4b, hBalSw4]; decide
  have hAuth5 : HostBridge.requireAuth env5 (.contract wUser) = ok env5 :=
    requireAuth_direct_invoker env5 wUser hEnv5NoS (by rw [hEnv5Auth, hEnv4Auth, h3bAuth, hEnv3Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hAdm5None : env5.state.store ⟨wSwap, .persistent, swapFeeCodec.encodeKey wTokB⟩ = none := by
    rw [hEnv5Other _ (by decide)]
    dsimp only [env4b, st4bStore, env4a, st4aStore, Storage.updateSlot]
    rw [ite_eq_right_iff.mpr (fun h => by injection h with _ _ hK; exact False.elim (swapFeeCodec_ne_reservedTotal hK)),
      ite_eq_right_iff.mpr (fun h => by injection h with _ _ hK; exact False.elim (swapFeeCodec_ne_referralFee hK)),
      hEnv4Other _ (by decide),
      h3bOther _ (by simp [swapFeeCodec, swapReservedTotalCodec]; decide)]
    simp only [env3a, Storage.updateSlot, ↓reduceIte]
  have hGetAdm5 : storageGetOn env5 wSwap swapFeeCodec wTokB = ok none :=
    (wStorageGet_of_valueAt env5 wSwap swapFeeCodec wTokB
      (by rw [h5Ctx, h4Ctx, h3bCtx, hSw3Ctx]; exact fun _ => rfl)).1 hAdm5None
  have hIdemp : swapClaimFeeBucketFlow wAddrs (.contract wUser) env5 .admin wTokB wFeeR = ok (0, env5) := by
    unfold swapClaimFeeBucketFlow
    rw [hAuth5, bind_ok]
    rw [show decide (wFeeR ≠ wAddrs.swapAggregatorId) = true from @decide_eq_true _ _ (by unfold wAddrs; decide),
      requireCond_true, bind_ok]
    simp only [wAddrs, hGetAdm5, Option.getD_none, bind_ok]
    simp only [show ((0 : Int) > 0) ↔ False by decide, ite_false]
  exact ⟨env1, env2, env3, env4, env5, hExec, hBalSw1, hGetRes1, rfl, hSweep, hBalSw3, hClaimAdm, hBalSw4, hClaimRef, hBalSw5, hIdemp⟩

/-- Witness 9: `migrateBlendFlow` executes debt leg (cap `1000`, actual `1000`) + withdraw leg
(`swept = 2000`) while clearing `FlashLoanOngoing` guard and preserving pre-existing `500` on Controller. -/
theorem migrateBlendFlow_concrete_nonvacuous :
    let req : MigrateBlendRequest :=
      { accountId := 8, hubId := 1, blendPoolId := wSwap,
        debtLegs := [⟨wTokB, 1000, 1000, wMarket⟩], withdrawLegs := [⟨wTokA, 1500, 2000, wMarket⟩],
        account := wAccount, colPriceWad := WAD, debtPriceWad := WAD, colDecimals := 7, debtDecimals := 7 }
    ∃ env0 aOut debtMkts colMkts next,
      sacBalOf wTokA env0.state.store wCtrl = 500 ∧
      migrateBlendFlow wAddrs (.contract wUser) env0 req = ok ((aOut, debtMkts, colMkts), next) ∧
      aOut.collateral = 2000 ∧ aOut.debt = 1000 ∧
      next.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none ∧
      sacBalOf wTokA next.state.store wCtrl = 500 ∧
      sacBalOf wTokB next.state.store wCtrl = 0 ∧
      sumBalances wTokA next.state.store wAddrs.allParties = sumBalances wTokA env0.state.store wAddrs.allParties ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  let envPre := wEnv wCtrl wUser "migrate_blend" [wTransferGrant wTokA wUser wCtrl 500]
  have hWfAPre := wStore_wellFormed wTokA (Or.inl rfl) envPre.state rfl rfl rfl
  have hWfBPre := wStore_wellFormed wTokB (Or.inr rfl) envPre.state rfl rfl rfl
  obtain ⟨envSetup, hSetup, hSetupCtx, hSetupWfA, hSetupAuth, hSetupTtl, hSetupNoS, hSetupOther⟩ :=
    sacTransferOn_grant_ok wUser wCtrl 500 (wCtx_permissive wCtrl wTokA) hWfAPre
      rfl rfl (by decide) (by decide) (wTransferGrant wTokA wUser wCtrl 500) rfl rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hSetupWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 envSetup.state wInitBal :=
    hWfBPre.of_other_contract_store hSetupNoS hSetupTtl hSetupWfA.noRef fun s hS => hSetupOther s (by rw [hS]; decide)
  obtain ⟨env0, hSetApp, h0Ctx, h0Auth, h0Ttl, h0NoS, h0Other⟩ :=
    storageSetOn_ok envSetup wCtrl blendPoolApprovedCodec wSwap true (by rw [hSetupCtx]; exact fun _ => rfl)
  have h0WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 env0.state (updateBal wInitBal wUser wCtrl 500) :=
    wStorageSet_preserves_sac (cid := wCtrl) hSetupWfA (h0NoS.trans hSetupNoS) h0Ttl (by decide)
      (fun _ h => by simp [blendPoolApprovedCodec] at h) h0Other
  have h0WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env0.state wInitBal :=
    wStorageSet_preserves_sac (cid := wCtrl) hSetupWfB (h0NoS.trans hSetupNoS) h0Ttl (by decide)
      (fun _ h => by simp [blendPoolApprovedCodec] at h) h0Other
  have hBalA0 : sacBalOf wTokA env0.state.store wCtrl = 500 := by
    rw [sacBalOf_eq_of_slot_eq (h0Other _ (by decide))]
    have hE := (sacTransferOn_balance_effect hSetup).2.2 (by decide)
    rw [hE.2.1]; simpa [envPre, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokA (Or.inl rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hBalB0 : sacBalOf wTokB env0.state.store wCtrl = 0 := by
    rw [sacBalOf_eq_of_slot_eq (h0Other _ (by decide)), sacBalOf_eq_of_slot_eq (hSetupOther _ (by decide))]
    simpa [envPre, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hAuth0 : HostBridge.requireAuth env0 (.contract wUser) = ok env0 :=
    requireAuth_direct_invoker env0 wUser (h0NoS.trans hSetupNoS) (by rw [h0Auth, hSetupAuth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  obtain ⟨ttlApp, hAppSlot⟩ := wStorageSetOn_sets hSetApp
  have hGetApp : storageGetOn env0 wCtrl blendPoolApprovedCodec wSwap = ok (some true) :=
    (wStorageGet_of_valueAt env0 wCtrl blendPoolApprovedCodec wSwap (by rw [h0Ctx, hSetupCtx]; exact fun _ => rfl)).2
      true ttlApp hAppSlot (by simp [blendPoolApprovedCodec])
  have h0Frames : env0.state.auth.frames = ⟨wCtrl, "migrate_blend", []⟩ :: [⟨wUser, "caller", []⟩] := by
    rw [h0Auth, hSetupAuth]; rfl
  have h0Exp : InvokerAuth.expire env0.state.auth.invokerTrackers = env0.state.auth.invokerTrackers := by
    rw [h0Auth, hSetupAuth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending]
  let dm1 : PoolMarketState := { wMarket with cash := wMarket.cash - 1000, totalBorrowed := wMarket.totalBorrowed + 1000 }
  obtain ⟨e2, h2, h2Ctx, h2WfB, h2Auth, h2Ttl, h2NoS, h2Other⟩ :=
    invokeTransferWriteEmit_direct_ok env0 wPool "pool_borrow" [StellarAsset.intValue 1000]
      wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ dm1 "pool_migrate_borrow" (StellarAsset.intValue 1000)
      (by rw [h0Ctx, hSetupCtx]; exact wCtx_permissive wCtrl wTokB) h0WfB
      (by rw [h0Frames]; rfl) (by rw [h0Frames]; rfl) (by decide) rfl h0Exp
      (by rw [h0Auth, hSetupAuth]; simp [envPre, wEnv, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.push, Auth.Tracker.push])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      (fun _ => by simp [poolMarketCodec])
  have h2WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 e2.state (updateBal wInitBal wUser wCtrl 500) :=
    h0WfA.of_other_contract_store h2NoS h2Ttl h2WfB.noRef fun s hS => h2Other s (by rw [hS]; decide) (by rw [hS]; decide)
  have hFgNone2 : e2.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none := by
    rw [h2Other _ (by decide) (by decide),
      h0Other _ (by simp [flashGuardCodec, blendPoolApprovedCodec]),
      hSetupOther _ (by decide)]
    simp [envPre, wEnv, wStore, wCtrl, wTokA, wTokB]
  have hGetFg2 : storageGetOn e2 wCtrl flashGuardCodec () = ok none :=
    (wStorageGet_of_valueAt e2 wCtrl flashGuardCodec () (by rw [h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)).1 hFgNone2
  obtain ⟨eGuard1, hSetFg1, hG1Ctx, hG1Auth, hG1Ttl, hG1NoS, hG1Other⟩ :=
    storageSetOn_ok e2 wCtrl flashGuardCodec () true (by rw [h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)
  have hG1WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 eGuard1.state (updateBal wInitBal wPool wCtrl 1000) :=
    wStorageSet_preserves_sac h2WfB (hG1NoS.trans h2NoS) hG1Ttl (by decide) (fun _ h => by simp [flashGuardCodec] at h) hG1Other
  have hG1WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eGuard1.state (updateBal wInitBal wUser wCtrl 500) :=
    wStorageSet_preserves_sac h2WfA (hG1NoS.trans h2NoS) hG1Ttl (by decide) (fun _ h => by simp [flashGuardCodec] at h) hG1Other
  let eGrant1 : EnvState := { eGuard1 with state := { eGuard1.state with
    auth := { eGuard1.state.auth with invokerTrackers :=
      eGuard1.state.auth.invokerTrackers ++ [InvokerAuth.Tracker.start wCtrl (wTransferGrant wTokB wCtrl wSwap 1000)] } } }
  have hGrant1 : addInvokerTransferGrant eGuard1 wTokB (.contract wCtrl) (.contract wSwap) 1000 = ok eGrant1 := by
    unfold addInvokerTransferGrant
    have hFr : eGuard1.state.auth.frames = ⟨wCtrl, "migrate_blend", []⟩ :: [⟨wUser, "caller", []⟩] := by
      rw [hG1Auth, h2Auth, h0Frames]
    simp [SourceAccountAuth.addInvokerGrants_appends _ _ _ _ hFr, eGrant1, wTransferGrant, StellarAsset.Address.value]
  let subRepayInv : Auth.Invocation RuntimeVal := ⟨wSwap, "submit_repay", [StellarAsset.intValue 1000]⟩
  let repEntered := LedgerState.pushAuthFrame subRepayInv eGrant1.state
  have hRepFrames : repEntered.auth.frames = subRepayInv :: ⟨wCtrl, "migrate_blend", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [repEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, eGrant1,
      hG1Auth, h2Auth, h0Frames]
  have hRepWfB0 : WellFormedSacToken wTokB wAddrs.allParties 600000 repEntered (updateBal wInitBal wPool wCtrl 1000) := by
    simpa [repEntered, LedgerState.pushAuthFrame, eGrant1, hG1NoS, h2NoS] using
      hG1WfB.withAuth (eGrant1.state.auth.pushFrame subRepayInv)
  have hRepTrackers : repEntered.auth.invokerTrackers =
      (eGuard1.state.auth.invokerTrackers.map (fun t => t.push subRepayInv)) ++
        [⟨wCtrl, ⟨wTransferGrant wTokB wCtrl wSwap 1000, [], [⟨subRepayInv, none⟩]⟩⟩] := by
    simp [repEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, eGrant1,
      InvokerAuth.pushTrackers, InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.Tracker.start]
  obtain ⟨stRep, hRepTr, hRepWfB, hRepAuth, hRepTtl, hRepNoS, hRepOther⟩ :=
    nestedSacTransfer_grant_ok (ctx := eGrant1.ctx) wCtrl wSwap 1000
      (by simp only [eGrant1, hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact wCtx_permissive wCtrl wTokB)
      hRepWfB0 (by rw [hRepFrames]; rfl) hRepFrames (by decide) (by decide)
      (wTransferGrant wTokB wCtrl wSwap 1000) rfl hRepTrackers
      (fun t ht => by
        simp only [List.mem_map] at ht
        rcases ht with ⟨t0, ht0, rfl⟩
        rw [hG1Auth, h2Auth, h0Auth, hSetupAuth] at ht0
        simp [envPre, wEnv, wAuthWithGrants, InvokerAuth.expire, InvokerAuth.Tracker.pending,
          InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.Tracker.start] at ht0
        rcases ht0 with rfl
        decide) rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hRepCall := ledgerCall_ok (st := eGrant1.state) (callee := wSwap) (func := "submit_repay")
    (args := [StellarAsset.intValue 1000])
    (by simp [LedgerState.State.activeFrames, eGrant1, hG1NoS, h2NoS, hG1Auth, h2Auth, h0Frames]; rfl)
    (by
      show (do nestedSacTransfer eGrant1.ctx wTokB (.contract wCtrl) (.contract wSwap) 1000; pure RuntimeVal.void).run repEntered =
        (.ok .void, stRep)
      simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
      rw [show nestedSacTransfer eGrant1.ctx wTokB (.contract wCtrl) (.contract wSwap) 1000 repEntered = (.ok (), stRep) from hRepTr]; rfl)
  let eRepOut : EnvState := { eGrant1 with state := LedgerState.popAuthFrame stRep }
  have hRepInv : HostBridge.invokeContract eGrant1 wSwap "submit_repay" [StellarAsset.intValue 1000]
      (do nestedSacTransfer eGrant1.ctx wTokB (.contract wCtrl) (.contract wSwap) 1000; pure RuntimeVal.void) =
      ok (.void, eRepOut) := by
    unfold HostBridge.invokeContract HostBridge.liftHost; rw [hRepCall]; rfl
  have hRemFg1 := wStorageRemoveOn_ok eRepOut wCtrl flashGuardCodec ()
    (by change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)
  let afterSubStore := Storage.updateSlot eRepOut.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ none
  set eAfterSubmit : EnvState := { eRepOut with state := { eRepOut.state with store := afterSubStore } }
  have hAfterDebt0 : sacBalOf wTokB eAfterSubmit.state.store wCtrl = 0 := by
    change sacBalOf wTokB (Storage.updateSlot stRep.store _ none) wCtrl = 0
    have hSlotNe : (⟨wTokB, .persistent, SacContractBalance.key wCtrl⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by decide
    dsimp only [sacBalOf, Storage.valueAt, Storage.updateSlot]
    rw [ite_eq_right_iff.mpr (fun h => absurd h hSlotNe)]
    have hE := (nestedSacTransfer_balance_effect hRepTr).2.2 (by decide)
    change sacBalOf wTokB stRep.store wCtrl = 0
    rw [hE.1]
    have hB2 : sacBalOf wTokB repEntered.store wCtrl = 1000 := by
      change sacBalOf wTokB eGuard1.state.store wCtrl = 1000
      rw [sacBalOf_eq_of_slot_eq (hG1Other _ (by decide))]
      have hE2 := (invokeTransferWriteEmit_spec (by decide) h2).2.2.2.1 (by decide)
      rw [hE2.2.1, hBalB0]; decide
    change sacBalOf wTokB repEntered.store wCtrl - 1000 = 0
    rw [hB2]; decide
  have hDebtLeg : migrateDebtLegStep wAddrs wSwap 1 env0 ⟨wTokB, 1000, 1000, wMarket⟩ = ok (dm1, eAfterSubmit) := by
    unfold migrateDebtLegStep
    have hC : decide (0 < (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ∧
        0 ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).repayActual ∧
        (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).repayActual ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ∧
        (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).cap ≤ (⟨wTokB, 1000, 1000, wMarket⟩ : BlendDebtLeg).market.cash ∧
        wSwap ≠ wAddrs.poolId ∧ wSwap ≠ wAddrs.controllerId) = true := by
      unfold wAddrs wMarket wSwap wPool wCtrl; decide
    have hGuard : withFlashGuard wAddrs e2 (fun eGuard => do
        let eGrant ← addInvokerTransferGrant eGuard wTokB (.contract wAddrs.controllerId) (.contract wSwap) 1000
        let res ← HostBridge.invokeContract eGrant wSwap "submit_repay" [StellarAsset.intValue 1000]
          (do nestedSacTransfer eGrant.ctx wTokB (.contract wAddrs.controllerId) (.contract wSwap) 1000; pure .void)
        ok ((), res.2)) = ok ((), eAfterSubmit) :=
      withFlashGuard_ok hGetFg2 rfl hSetFg1 (by simp only [wAddrs, hGrant1, hRepInv, bind_ok]) hRemFg1
    rw [hC, requireCond_true, bind_ok]
    dsimp only
    rw [show invokeTransferWriteEmit env0 wAddrs.poolId "pool_borrow" [StellarAsset.intValue 1000]
        wTokB (.contract wAddrs.poolId) (.contract wAddrs.controllerId) 1000 poolMarketCodec
        ⟨1, wTokB⟩ dm1 "pool_migrate_borrow" (StellarAsset.intValue 1000) = ok e2 from by
      simp only [wAddrs, dm1]; exact h2, bind_ok]
    rw [hGuard, bind_ok_pair]
    simp only [wAddrs, hAfterDebt0, hBalB0, show (0 : Int) - 0 = 0 by decide,
      show requireCond (decide ((0 : Int) ≤ 0 ∧ (0 : Int) ≤ 1000)) = ok () by simp [requireCond], bind_ok]
    exact ite_eq_right_iff.mpr (fun h => absurd h (by decide))
  have hSubFrames : eAfterSubmit.state.auth.frames = ⟨wCtrl, "migrate_blend", []⟩ :: [⟨wUser, "caller", []⟩] := by
    change stRep.auth.popFrame.frames = _
    rw [hRepAuth]
    simp [repEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, SourceAccountAuth.State.popFrame,
      eGrant1, hG1Auth, h2Auth, h0Frames]
  have hSubExp : InvokerAuth.expire eAfterSubmit.state.auth.invokerTrackers = eAfterSubmit.state.auth.invokerTrackers := by
    dsimp only [eAfterSubmit, eRepOut, LedgerState.popAuthFrame, SourceAccountAuth.State.popFrame]
    rw [hRepAuth]
    simp [repEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      eGrant1, InvokerAuth.popTrackers, InvokerAuth.pushTrackers, InvokerAuth.Tracker.pop, Auth.Tracker.pop,
      InvokerAuth.Tracker.push, Auth.Tracker.push, hG1Auth, h2Auth, h0Auth, hSetupAuth, envPre, wEnv,
      wAuthWithGrants, InvokerAuth.Tracker.start, InvokerAuth.expire, InvokerAuth.Tracker.pending, List.dropWhile]
  have hSubNoS : eAfterSubmit.state.signedAuthorization = none := by
    simp [eAfterSubmit, eRepOut, LedgerState.popAuthFrame, hRepNoS]
  have hSubWfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eAfterSubmit.state (updateBal wInitBal wUser wCtrl 500) := by
    refine hG1WfA.of_other_contract_store hSubNoS hRepTtl ?_ ?_
    · intro c ref
      have hNe : (⟨c, .persistent, .executableTag ref⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by
        intro h; injection h with _ _ hK; simp [flashGuardCodec] at hK
      dsimp only [eAfterSubmit, afterSubStore, eRepOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hRepWfB.noRef c ref
    · intro slot hS
      have hNe : slot ≠ ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ :=
        fun h => (by decide : wTokA ≠ wCtrl) (by rw [← hS, h])
      dsimp only [eAfterSubmit, afterSubStore, eRepOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hRepOther slot (by rw [hS]; decide)
  have hFgNoneSub : eAfterSubmit.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none := by
    simp [eAfterSubmit, afterSubStore, Storage.updateSlot]
  have hGetFgSub : storageGetOn eAfterSubmit wCtrl flashGuardCodec () = ok none :=
    (wStorageGet_of_valueAt eAfterSubmit wCtrl flashGuardCodec ()
      (by change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)).1 hFgNoneSub
  obtain ⟨eGuard2, hSetFg2, hG2Ctx, hG2Auth, hG2Ttl, hG2NoS, hG2Other⟩ :=
    storageSetOn_ok eAfterSubmit wCtrl flashGuardCodec () true
      (by change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)
  have hG2WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eGuard2.state (updateBal wInitBal wUser wCtrl 500) :=
    wStorageSet_preserves_sac hSubWfA (hG2NoS.trans hSubNoS) hG2Ttl (by decide) (fun _ h => by simp [flashGuardCodec] at h) hG2Other
  let subWdInv : Auth.Invocation RuntimeVal := ⟨wSwap, "submit_withdraw", []⟩
  let wdEntered := LedgerState.pushAuthFrame subWdInv eGuard2.state
  have hWdFrames : wdEntered.auth.frames = subWdInv :: ⟨wCtrl, "migrate_blend", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [wdEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hG2Auth, hSubFrames]
  have hWdExp : InvokerAuth.expire wdEntered.auth.invokerTrackers = wdEntered.auth.invokerTrackers := by
    dsimp only [wdEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      InvokerAuth.pushTrackers, eAfterSubmit, eRepOut, LedgerState.popAuthFrame, SourceAccountAuth.State.popFrame]
    rw [hG2Auth]
    dsimp only [eAfterSubmit, eRepOut, LedgerState.popAuthFrame, SourceAccountAuth.State.popFrame]
    rw [hRepAuth]
    simp [repEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame,
      eGrant1, InvokerAuth.popTrackers, InvokerAuth.pushTrackers, InvokerAuth.Tracker.pop, Auth.Tracker.pop,
      InvokerAuth.Tracker.push, Auth.Tracker.push, hG1Auth, h2Auth, h0Auth, hSetupAuth, envPre, wEnv,
      wAuthWithGrants, InvokerAuth.Tracker.start, InvokerAuth.expire, InvokerAuth.Tracker.pending, List.dropWhile]
  have hWdWfA0 : WellFormedSacToken wTokA wAddrs.allParties 600000 wdEntered (updateBal wInitBal wUser wCtrl 500) := by
    simpa [wdEntered, LedgerState.pushAuthFrame, hG2NoS, hSubNoS] using hG2WfA.withAuth (eGuard2.state.auth.pushFrame subWdInv)
  obtain ⟨stWd, hWdTr, hWdWfA, hWdAuth, hWdTtl, hWdNoS, hWdOther⟩ :=
    nestedSacTransfer_direct_ok (ctx := eGuard2.ctx) wSwap wCtrl 2000
      (by rw [hG2Ctx]; change PermissiveCtx (withContractCtx eGuard1.ctx wTokA) wTokA 600000
          rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact wCtx_permissive wCtrl wTokA)
      hWdWfA0 (by rw [hWdFrames]; rfl) hWdFrames (by decide) rfl hWdExp
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hWdCall := ledgerCall_ok (st := eGuard2.state) (callee := wSwap) (func := "submit_withdraw") (args := [])
    (by simp [LedgerState.State.activeFrames, hG2NoS, hSubNoS, hG2Auth, hSubFrames]; rfl)
    (by
      show (do nestedSacTransfer eGuard2.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000; pure RuntimeVal.void).run wdEntered =
        (.ok .void, stWd)
      simp only [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
      rw [show nestedSacTransfer eGuard2.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000 wdEntered = (.ok (), stWd) from hWdTr]; rfl)
  let eWdOut : EnvState := { eGuard2 with state := LedgerState.popAuthFrame stWd }
  have hWdInv : HostBridge.invokeContract eGuard2 wSwap "submit_withdraw" []
      (do nestedSacTransfer eGuard2.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000; pure RuntimeVal.void) =
      ok (.void, eWdOut) := by
    unfold HostBridge.invokeContract HostBridge.liftHost; rw [hWdCall]; rfl
  have hRemFg2 := wStorageRemoveOn_ok eWdOut wCtrl flashGuardCodec ()
    (by rw [hG2Ctx]; change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact fun _ => rfl)
  let afterSweepStore := Storage.updateSlot eWdOut.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ none
  set eAfterSweep : EnvState := { eWdOut with state := { eWdOut.state with store := afterSweepStore } }
  have hSwNoS : eAfterSweep.state.signedAuthorization = none := by
    simp [eAfterSweep, eWdOut, LedgerState.popAuthFrame, hWdNoS]
  have hSwAuth : eAfterSweep.state.auth = eAfterSubmit.state.auth := by
    change stWd.auth.popFrame = _; rw [hWdAuth]
    change (eGuard2.state.auth.pushFrame subWdInv).popFrame = _
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants,
      afterFailedChild_eq_self eGuard2.state.auth (by rw [hG2Auth]; exact hSubExp), hG2Auth]
  have hSwWfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eAfterSweep.state
      (updateBal (updateBal wInitBal wUser wCtrl 500) wSwap wCtrl 2000) := by
    refine hWdWfA.of_other_contract_store hSwNoS rfl ?_ ?_
    · intro c ref
      have hNe : (⟨c, .persistent, .executableTag ref⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by
        intro h; injection h with _ _ hK; simp [flashGuardCodec] at hK
      dsimp only [eAfterSweep, afterSweepStore, eWdOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hWdWfA.noRef c ref
    · intro slot hS
      have hNe : slot ≠ ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ :=
        fun h => (by decide : wTokA ≠ wCtrl) (by rw [← hS, h])
      dsimp only [eAfterSweep, afterSweepStore, eWdOut, LedgerState.popAuthFrame, Storage.updateSlot]
      exact ite_eq_right_iff.mpr (fun h => absurd h hNe)
  have hBalA_sub : sacBalOf wTokA eAfterSubmit.state.store wCtrl = 500 := by
    have hSlotNe : (⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by decide
    have hS : eAfterSubmit.state.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ =
        e2.state.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ := by
      dsimp only [eAfterSubmit, afterSubStore, eRepOut, LedgerState.popAuthFrame, Storage.updateSlot]
      have hRepStore : repEntered.store = eGuard1.state.store := rfl
      rw [ite_eq_right_iff.mpr (fun h => absurd h hSlotNe), hRepOther _ (by decide), hRepStore, hG1Other _ (by decide)]
    rw [sacBalOf_eq_of_slot_eq hS, sacBalOf_eq_of_slot_eq (h2Other _ (by decide) (by decide)), hBalA0]
  have hBalA_sw : sacBalOf wTokA eAfterSweep.state.store wCtrl = 2500 := by
    have hSlotNe : (⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by decide
    have hS : eAfterSweep.state.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ =
        stWd.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ := by
      dsimp only [eAfterSweep, afterSweepStore, eWdOut, LedgerState.popAuthFrame, Storage.updateSlot]
      exact ite_eq_right_iff.mpr (fun h => absurd h hSlotNe)
    rw [sacBalOf_eq_of_slot_eq hS]
    have hE := (nestedSacTransfer_balance_effect hWdTr).2.2 (by decide)
    rw [hE.2.1]; change sacBalOf wTokA eGuard2.state.store wCtrl + 2000 = 2500
    rw [sacBalOf_eq_of_slot_eq (hG2Other _ (by decide)), hBalA_sub]; decide
  obtain ⟨e3, h3Tr, h3Ctx, h3WfA, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 2000
      (by change PermissiveCtx (withContractCtx eGuard2.ctx wTokA) wTokA 600000
          rw [hG2Ctx]; change PermissiveCtx (withContractCtx eGuard1.ctx wTokA) wTokA 600000
          rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]; exact wCtx_permissive wCtrl wTokA)
      hSwWfA (by rw [hSwAuth, hSubFrames]; rfl) (by rw [hSwAuth, hSubFrames])
      (by decide) rfl (by rw [hSwAuth]; exact hSubExp)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let cm1 : PoolMarketState := { wMarket with cash := wMarket.cash + 2000, totalSupplied := wMarket.totalSupplied + 2000 }
  obtain ⟨e4, h4, h4Ctx, h4Auth, h4Ttl, h4NoS, h4NoRef, h4Other⟩ :=
    invokeWriteEmit_ok e3 wPool "pool_supply" [StellarAsset.intValue 2000]
      poolMarketCodec ⟨1, wTokA⟩ cm1 "pool_migrate_supply" (StellarAsset.intValue 2000)
      (by rw [h3Ctx]; change ∀ s, eGuard2.ctx.storage.footprint s = _; rw [hG2Ctx]
          change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]
          exact fun _ => rfl)
      h3NoS (by rw [h3Auth, hSwAuth, hSubFrames]; rfl) (by rw [h3Auth, hSwAuth]; exact hSubExp)
      (fun _ => by simp [poolMarketCodec])
  have hWdLeg : migrateWithdrawLegStep wAddrs wSwap 1 eAfterSubmit ⟨wTokA, 1500, 2000, wMarket⟩ = ok (cm1, e4) := by
    unfold migrateWithdrawLegStep
    have hC1 : decide (0 < (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).sweptAmount ∧
        (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).minDeposit ≤
          (⟨wTokA, 1500, 2000, wMarket⟩ : BlendWithdrawLeg).sweptAmount ∧
        wSwap ≠ wAddrs.poolId ∧ wSwap ≠ wAddrs.controllerId) = true := by
      unfold wAddrs wSwap wPool wCtrl; decide
    have hC2 : decide ((1500 : Int) ≤ 2500 - 500 ∧ (0 : Int) < 2500 - 500) = true := by decide
    have hGuard2 : withFlashGuard wAddrs eAfterSubmit (fun eGuard => do
        let res ← HostBridge.invokeContract eGuard wSwap "submit_withdraw" []
          (do nestedSacTransfer eGuard.ctx wTokA (.contract wSwap) (.contract wAddrs.controllerId) 2000; pure .void)
        ok ((), res.2)) = ok ((), eAfterSweep) :=
      withFlashGuard_ok hGetFgSub rfl hSetFg2 (by simp only [wAddrs, hWdInv, bind_ok]) hRemFg2
    rw [hC1, requireCond_true, bind_ok, hGuard2, bind_ok_pair]
    dsimp only
    simp only [wAddrs, hBalA_sub]
    rw [show decide ((1500 : Int) ≤ sacBalOf wTokA eAfterSweep.state.store wCtrl - 500 ∧
        (0 : Int) < sacBalOf wTokA eAfterSweep.state.store wCtrl - 500) = true from by rw [hBalA_sw]; decide]
    simp only [requireCond_true, bind_ok, hBalA_sw, show (2500 : Int) - 500 = 2000 by decide, h3Tr, h4, cm1]
  let aOut : AccountPositionState := { wAccount with collateral := 2000, debt := 1000 }
  have hHealth : isHealthyUsdWad aOut.collateral aOut.debt aOut.ltvBps WAD WAD 7 7 = true := by
    unfold isHealthyUsdWad assetUsdWad aOut wAccount WAD BPS; decide
  obtain ⟨e5, h5, _, _, _, _, _⟩ :=
    storageSetOn_ok e4 wCtrl controllerAccountCodec 8 aOut
      (by rw [h4Ctx, h3Ctx]; change ∀ s, eGuard2.ctx.storage.footprint s = _; rw [hG2Ctx]
          change ∀ s, eGuard1.ctx.storage.footprint s = _; rw [hG1Ctx, h2Ctx, h0Ctx, hSetupCtx]
          exact fun _ => rfl)
  obtain ⟨e6, h6, _, h6Store, _⟩ := emitEventOn_spec e5 wCtrl [.symbol "migrate_blend".toUTF8] (StellarAsset.intValue 2000)
  have hFlow : migrateBlendFlow wAddrs (.contract wUser) env0 req = ok ((aOut, [dm1], [cm1]), e6) := by
    unfold migrateBlendFlow
    have hC0 : decide ((req.debtLegs ≠ [] ∨ req.withdrawLegs ≠ []) ∧
        (req.debtLegs.map (·.tokenId)).Nodup ∧ req.debtLegs.all (fun d => decide (0 < d.cap)) ∧
        req.blendPoolId ≠ wAddrs.poolId ∧ req.blendPoolId ≠ wAddrs.controllerId ∧
        0 < req.colPriceWad ∧ 0 < req.debtPriceWad) = true := by
      unfold req wAddrs wSwap wPool wCtrl WAD; decide
    have hDL : migrateDebtLegs wAddrs wSwap 1 env0 [⟨wTokB, 1000, 1000, wMarket⟩] = ok ([dm1], eAfterSubmit) := by
      unfold migrateDebtLegs; rw [hDebtLeg, bind_ok]; unfold migrateDebtLegs; rw [bind_ok]
    have hWL : migrateWithdrawLegs wAddrs wSwap 1 eAfterSubmit [⟨wTokA, 1500, 2000, wMarket⟩] = ok ([cm1], e4) := by
      unfold migrateWithdrawLegs; rw [hWdLeg, bind_ok]; unfold migrateWithdrawLegs; rw [bind_ok]
    simp only [hAuth0, bind_ok]
    rw [hC0, requireCond_true, bind_ok]
    simp only [wAddrs, req, hGetApp, Option.getD_some, bind_ok]
    rw [show requireCond true = ok () from rfl, bind_ok]
    have hDL' := hDL; dsimp only [wAddrs] at hDL'
    have hWL' := hWL; dsimp only [wAddrs] at hWL'
    rw [hDL', bind_ok_pair, hWL', bind_ok_pair]
    simp only [List.map, List.sum_cons, List.sum_nil, Int.add_zero]
    have hHealth' : isHealthyUsdWad (wAccount.collateral + 2000) (wAccount.debt + 1000) wAccount.ltvBps WAD WAD 7 7 = true := hHealth
    rw [hHealth', requireCond_true, bind_ok]
    rw [show ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } : AccountPositionState) = aOut from by
      unfold aOut wAccount; simp]
    rw [show storageSetOn e4 wCtrl controllerAccountCodec 8 aOut = ok e5 from h5]
    simp only [bind_ok]
    rw [show emitEventOn e5 wCtrl [.symbol "migrate_blend".toUTF8] (StellarAsset.intValue 2000) = ok e6 from h6, bind_ok]
  have hSpec := migrateBlendFlow_conservation_and_isolation wAddrs (.contract wUser) env0 e6 req
    aOut [dm1] [cm1] wAddrs.allParties wAddrs_distinct
    (fun d hd => by simp [req] at hd; subst hd; exact ⟨wTokB_disjoint, by decide⟩)
    (fun w hw => by simp [req] at hw; subst hw; exact ⟨wTokA_disjoint, by decide⟩)
    (by unfold ProtocolAddrs.allParties wAddrs; decide)
    (by w_party) (by w_party) (by unfold req; w_party) hFlow
  have hFgClear : e6.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none := by
    rw [h6Store, storageSetOn_preserves_other_slots h5 _ (by simp [flashGuardCodec, controllerAccountCodec]),
      h4Other _ (by decide), h3Other _ (by decide)]
    simp [eAfterSweep, afterSweepStore, Storage.updateSlot]
  exact ⟨env0, aOut, [dm1], [cm1], e6, hBalA0, hFlow, rfl, rfl, hFgClear,
    by simpa [wAddrs] using hSpec.2.2.2.2.2.1 wTokA wTokA_disjoint |>.trans hBalA0,
    by simpa [wAddrs] using hSpec.2.2.2.2.2.1 wTokB wTokB_disjoint |>.trans hBalB0,
    hSpec.2.2.2.2.2.2.1 wTokA wTokA_disjoint (by decide),
    hSpec.2.2.2.2.2.2.1 wTokB wTokB_disjoint (by decide)⟩

/-- Witness 10: expanded `flashPositionMultiFlow` with `debtTokenId = wTokB ∈ refundAssets`
enforces delta-only refund (`150`), leaving pre-existing `500` `wTokB` untouched on Controller. -/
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
      next.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none ∧
      sacBalOf wTokB next.state.store wCtrl = 500 ∧
      sacBalOf wTokA next.state.store wCtrl = 0 ∧
      sumBalances wTokA next.state.store wAddrs.allParties = sumBalances wTokA env0.state.store wAddrs.allParties ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  let envPre := wEnv wCtrl wUser "flash_position" [wTransferGrant wTokB wUser wCtrl 500]
  have hWfAPre := wStore_wellFormed wTokA (Or.inl rfl) envPre.state rfl rfl rfl
  have hWfBPre := wStore_wellFormed wTokB (Or.inr rfl) envPre.state rfl rfl rfl
  obtain ⟨env0, hSetup, h0Ctx, h0WfB, h0Auth, h0Ttl, h0NoS, h0Other⟩ :=
    sacTransferOn_grant_ok wUser wCtrl 500 (wCtx_permissive wCtrl wTokB) hWfBPre
      rfl rfl (by decide) (by decide) (wTransferGrant wTokB wUser wCtrl 500) rfl rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have h0WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 env0.state wInitBal :=
    hWfAPre.of_other_contract_store h0NoS h0Ttl h0WfB.noRef fun s hS => h0Other s (by rw [hS]; decide)
  have hBalB0 : sacBalOf wTokB env0.state.store wCtrl = 500 := by
    have hE := (sacTransferOn_balance_effect hSetup).2.2 (by decide)
    rw [hE.2.1]; simpa [envPre, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokB (Or.inr rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hBalA0 : sacBalOf wTokA env0.state.store wCtrl = 0 := by
    rw [sacBalOf_eq_of_slot_eq (h0Other _ (by decide))]
    simpa [envPre, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using
      wStore_sacBal_tok wTokA (Or.inl rfl) wCtrl (Or.inr (Or.inr (Or.inl rfl)))
  have hAuth0 : HostBridge.requireAuth env0 (.contract wUser) = ok env0 :=
    requireAuth_direct_invoker env0 wUser h0NoS (by rw [h0Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have h0Frames : env0.state.auth.frames = ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := by
    rw [h0Auth]; rfl
  have h0Exp : InvokerAuth.expire env0.state.auth.invokerTrackers = env0.state.auth.invokerTrackers := by
    rw [h0Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending]
  let debtMkt1 : PoolMarketState := { wMarket with cash := wMarket.cash - 1000, totalBorrowed := wMarket.totalBorrowed + 1000 }
  obtain ⟨e2, h2, h2Ctx, h2WfB, h2Auth, h2Ttl, h2NoS, h2Other⟩ :=
    invokeTransferWriteEmit_direct_ok env0 wPool "pool_borrow" [StellarAsset.intValue 1000]
      wCtrl 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1 "pool_flash_borrow" (StellarAsset.intValue 1000)
      (by rw [h0Ctx]; exact wCtx_permissive wCtrl wTokB) h0WfB
      (by rw [h0Frames]; rfl) (by rw [h0Frames]; rfl) (by decide) rfl h0Exp
      (by rw [h0Auth]; simp [envPre, wEnv, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.push, Auth.Tracker.push])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      (fun _ => by simp [poolMarketCodec])
  have h2WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 e2.state wInitBal :=
    h0WfA.of_other_contract_store h2NoS h2Ttl h2WfB.noRef fun s hS => h2Other s (by rw [hS]; decide) (by rw [hS]; decide)
  obtain ⟨e3, h3, h3Ctx, h3WfB, h3Auth, h3Ttl, h3NoS, h3Other⟩ :=
    sacTransferOn_direct_ok wCtrl wSwap 1000 (by rw [h2Ctx, h0Ctx]; exact wCtx_permissive wCtrl wTokB) h2WfB
      (by rw [h2Auth, h0Frames]; rfl) (by rw [h2Auth, h0Frames])
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl (by rw [h2Auth]; exact h0Exp)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have h3WfA : WellFormedSacToken wTokA wAddrs.allParties 600000 e3.state wInitBal :=
    h2WfA.of_other_contract_store h3NoS h3Ttl h3WfB.noRef fun s hS => h3Other s (by rw [hS]; decide)
  have hFgNone3 : e3.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none := by
    rw [h3Other _ (by decide), h2Other _ (by decide) (by decide), h0Other _ (by decide)]
    simp [envPre, wEnv, wStore, wCtrl, wTokA, wTokB]
  have hGetFg3 : storageGetOn e3 wCtrl flashGuardCodec () = ok none :=
    (wStorageGet_of_valueAt e3 wCtrl flashGuardCodec () (by rw [h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)).1 hFgNone3
  obtain ⟨eGuard, hSetFg, hGCtx, hGAuth, hGTtl, hGNoS, hGOther⟩ :=
    storageSetOn_ok e3 wCtrl flashGuardCodec () true (by rw [h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)
  have hGWfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eGuard.state wInitBal :=
    wStorageSet_preserves_sac h3WfA (hGNoS.trans h3NoS) hGTtl (by decide) (fun _ h => by simp [flashGuardCodec] at h) hGOther
  have hGWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 eGuard.state
      (updateBal (updateBal (updateBal wInitBal wUser wCtrl 500) wPool wCtrl 1000) wCtrl wSwap 1000) :=
    wStorageSet_preserves_sac h3WfB (hGNoS.trans h3NoS) hGTtl (by decide) (fun _ h => by simp [flashGuardCodec] at h) hGOther
  let cbInv : Auth.Invocation RuntimeVal := ⟨wSwap, "execute_flash_position", []⟩
  let cbEntered := LedgerState.pushAuthFrame cbInv eGuard.state
  have hCbFrames : cbEntered.auth.frames = cbInv :: ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := by
    simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hGAuth, h3Auth, h2Auth, h0Frames]
  have hCbExp : InvokerAuth.expire cbEntered.auth.invokerTrackers = cbEntered.auth.invokerTrackers := by
    have hEq : cbEntered.auth.invokerTrackers = e3.state.auth.invokerTrackers.map (fun t => t.push cbInv) := by
      simp [cbEntered, LedgerState.pushAuthFrame, SourceAccountAuth.State.pushFrame, hGAuth, InvokerAuth.pushTrackers]
    rw [hEq, h3Auth, h2Auth, h0Auth]
    simp [InvokerAuth.Tracker.push, Auth.Tracker.push, InvokerAuth.Tracker.start,
      InvokerAuth.expire, InvokerAuth.Tracker.pending]
  have hCbWfA0 : WellFormedSacToken wTokA wAddrs.allParties 600000 cbEntered wInitBal := by
    simpa [cbEntered, LedgerState.pushAuthFrame, hGNoS, h3NoS] using hGWfA.withAuth (eGuard.state.auth.pushFrame cbInv)
  have hCbWfB0 : WellFormedSacToken wTokB wAddrs.allParties 600000 cbEntered
      (updateBal (updateBal (updateBal wInitBal wUser wCtrl 500) wPool wCtrl 1000) wCtrl wSwap 1000) := by
    simpa [cbEntered, LedgerState.pushAuthFrame, hGNoS, h3NoS] using hGWfB.withAuth (eGuard.state.auth.pushFrame cbInv)
  obtain ⟨stCb1, hCbTr1, hCb1WfA, hCb1Auth, hCb1Ttl, hCb1NoS, hCb1Other⟩ :=
    nestedSacTransfer_direct_ok (ctx := eGuard.ctx) wSwap wCtrl 2000
      (by rw [hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact wCtx_permissive wCtrl wTokA) hCbWfA0
      (by rw [hCbFrames]; rfl) hCbFrames (by decide) rfl hCbExp
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hCb1WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 stCb1
      (updateBal (updateBal (updateBal wInitBal wUser wCtrl 500) wPool wCtrl 1000) wCtrl wSwap 1000) :=
    (hCbWfB0.withAuth stCb1.auth).of_other_contract_store hCb1NoS hCb1Ttl hCb1WfA.noRef fun s hS => hCb1Other s (by rw [hS]; decide)
  have hCb1Frames : stCb1.auth.frames = cbInv :: ⟨wCtrl, "flash_position", []⟩ :: [⟨wUser, "caller", []⟩] := by
    rw [hCb1Auth]; exact hCbFrames
  have hCb1Exp : InvokerAuth.expire stCb1.auth.invokerTrackers = stCb1.auth.invokerTrackers := by
    rw [hCb1Auth]; exact hCbExp
  obtain ⟨stCb2, hCbTr2, hCb2WfB, hCb2Auth, hCb2Ttl, hCb2NoS, hCb2Other⟩ :=
    nestedSacTransfer_direct_ok (ctx := eGuard.ctx) wSwap wCtrl 150
      (by rw [hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact wCtx_permissive wCtrl wTokB) hCb1WfB
      (by rw [hCb1Frames]; rfl) hCb1Frames (by decide) rfl hCb1Exp
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  have hCbCall := ledgerCall_ok (st := eGuard.state) (callee := wSwap) (func := "execute_flash_position") (args := [])
    (by simp [LedgerState.State.activeFrames, hGNoS, h3NoS, hGAuth, h3Auth, h2Auth, h0Frames]; rfl)
    (by
      show (do nestedTransferListToCtrl eGuard.ctx wSwap wCtrl [(wTokA, 2000), (wTokB, 150)]; pure RuntimeVal.void).run cbEntered =
        (.ok .void, stCb2)
      unfold nestedTransferListToCtrl
      simp only [show ((2000 : Int) > 0) = true by decide, ↓reduceIte,
        Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk, StateT.bind, Pure.pure, ExceptT.pure]
      rw [show nestedSacTransfer eGuard.ctx wTokA (.contract wSwap) (.contract wCtrl) 2000 cbEntered = (.ok (), stCb1) from hCbTr1]
      unfold nestedTransferListToCtrl
      simp only [show ((150 : Int) > 0) = true by decide, ↓reduceIte, StateT.bind, Pure.pure,
        Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.mk]
      rw [show nestedSacTransfer eGuard.ctx wTokB (.contract wSwap) (.contract wCtrl) 150 stCb1 = (.ok (), stCb2) from hCbTr2]; rfl)
  let eCbOut : EnvState := { eGuard with state := LedgerState.popAuthFrame stCb2 }
  have hCbInv : HostBridge.invokeContract eGuard wSwap "execute_flash_position" []
      (do nestedTransferListToCtrl eGuard.ctx wSwap wCtrl [(wTokA, 2000), (wTokB, 150)]; pure RuntimeVal.void) =
      ok (.void, eCbOut) := by
    unfold HostBridge.invokeContract HostBridge.liftHost; rw [hCbCall]; rfl
  have hRemFg := wStorageRemoveOn_ok eCbOut wCtrl flashGuardCodec ()
    (by rw [hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)
  let afterCbStore := Storage.updateSlot eCbOut.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ none
  set eAfterCb : EnvState := { eCbOut with state := { eCbOut.state with store := afterCbStore } }
  have hAfterNoS : eAfterCb.state.signedAuthorization = none := by
    simp [eAfterCb, eCbOut, LedgerState.popAuthFrame, hCb2NoS]
  have hAfterAuth : eAfterCb.state.auth = env0.state.auth := by
    change stCb2.auth.popFrame = _; rw [hCb2Auth, hCb1Auth]
    change (eGuard.state.auth.pushFrame cbInv).popFrame = _
    rw [SourceAccountAuth.pop_pushed_frame_expires_pending_grants,
      afterFailedChild_eq_self eGuard.state.auth (by rw [hGAuth, h3Auth, h2Auth]; exact h0Exp),
      hGAuth, h3Auth, h2Auth]
  have hAfterWfA : WellFormedSacToken wTokA wAddrs.allParties 600000 eAfterCb.state (updateBal wInitBal wSwap wCtrl 2000) := by
    refine hCb1WfA.of_other_contract_store hAfterNoS hCb2Ttl ?_ ?_
    · intro c ref
      have hNe : (⟨c, .persistent, .executableTag ref⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by
        intro h; injection h with _ _ hK; simp [flashGuardCodec] at hK
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hCb2WfB.noRef c ref
    · intro slot hS
      have hNe : slot ≠ ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ :=
        fun h => (by decide : wTokA ≠ wCtrl) (by rw [← hS, h])
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hCb2Other slot (by rw [hS]; decide)
  have hAfterWfB : WellFormedSacToken wTokB wAddrs.allParties 600000 eAfterCb.state
      (updateBal (updateBal (updateBal (updateBal wInitBal wUser wCtrl 500) wPool wCtrl 1000) wCtrl wSwap 1000) wSwap wCtrl 150) := by
    refine hCb2WfB.of_other_contract_store hAfterNoS rfl ?_ ?_
    · intro c ref
      have hNe : (⟨c, .persistent, .executableTag ref⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
          ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by
        intro h; injection h with _ _ hK; simp [flashGuardCodec] at hK
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hNe)]
      exact hCb2WfB.noRef c ref
    · intro slot hS
      have hNe : slot ≠ ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ :=
        fun h => (by decide : wTokB ≠ wCtrl) (by rw [← hS, h])
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      exact ite_eq_right_iff.mpr (fun h => absurd h hNe)
  have hBalA3 : sacBalOf wTokA e3.state.store wCtrl = 0 := by
    rw [sacBalOf_eq_of_slot_eq (h3Other _ (by decide)), sacBalOf_eq_of_slot_eq (h2Other _ (by decide) (by decide)), hBalA0]
  have hBalB3 : sacBalOf wTokB e3.state.store wCtrl = 500 := by
    have hE3 := (sacTransferOn_balance_effect h3).2.2 (by decide)
    have hE2 := (invokeTransferWriteEmit_spec (by decide) h2).2.2.2.1 (by decide)
    rw [hE3.1, hE2.2.1, hBalB0]; decide
  have hBalAAfter : sacBalOf wTokA eAfterCb.state.store wCtrl = 2000 := by
    have hSlotNe : (⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by decide
    have hS : eAfterCb.state.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ =
        stCb1.store ⟨wTokA, .persistent, SacContractBalance.key wCtrl⟩ := by
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      rw [ite_eq_right_iff.mpr (fun h => absurd h hSlotNe), hCb2Other _ (by decide)]
    rw [sacBalOf_eq_of_slot_eq hS]
    have hE := (nestedSacTransfer_balance_effect hCbTr1).2.2 (by decide)
    rw [hE.2.1]; dsimp only [cbEntered, LedgerState.pushAuthFrame]
    rw [sacBalOf_eq_of_slot_eq (hGOther _ (by decide)), hBalA3]; decide
  have hBalBAfter : sacBalOf wTokB eAfterCb.state.store wCtrl = 650 := by
    have hSlotNe : (⟨wTokB, .persistent, SacContractBalance.key wCtrl⟩ : Storage.Slot Auth.ContractId RuntimeVal) ≠
        ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ := by decide
    have hS : eAfterCb.state.store ⟨wTokB, .persistent, SacContractBalance.key wCtrl⟩ =
        stCb2.store ⟨wTokB, .persistent, SacContractBalance.key wCtrl⟩ := by
      dsimp only [eAfterCb, afterCbStore, eCbOut, LedgerState.popAuthFrame, Storage.updateSlot]
      exact ite_eq_right_iff.mpr (fun h => absurd h hSlotNe)
    rw [sacBalOf_eq_of_slot_eq hS]
    have hE := (nestedSacTransfer_balance_effect hCbTr2).2.2 (by decide)
    rw [hE.2.1, sacBalOf_eq_of_slot_eq (hCb1Other _ (by decide))]
    dsimp only [cbEntered, LedgerState.pushAuthFrame]
    rw [sacBalOf_eq_of_slot_eq (hGOther _ (by decide)), hBalB3]; decide
  obtain ⟨eCol1, hColTr, hCol1Ctx, hCol1WfA, hCol1Auth, hCol1Ttl, hCol1NoS, hCol1Other⟩ :=
    sacTransferOn_direct_ok wCtrl wPool 2000 (by rw [hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact wCtx_permissive wCtrl wTokA) hAfterWfA
      (by rw [hAfterAuth, h0Frames]; rfl) (by rw [hAfterAuth, h0Frames])
      (by decide) rfl (by rw [hAfterAuth]; exact h0Exp)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let colMkt1 : PoolMarketState := { wMarket with cash := wMarket.cash + 2000, totalSupplied := wMarket.totalSupplied + 2000 }
  obtain ⟨e5, h5, h5Ctx, h5Auth, h5Ttl, h5NoS, h5NoRef, h5Other⟩ :=
    invokeWriteEmit_ok eCol1 wPool "pool_supply" [StellarAsset.intValue 2000]
      poolMarketCodec ⟨1, wTokA⟩ colMkt1 "pool_flash_supply" (StellarAsset.intValue 2000)
      (by rw [hCol1Ctx, hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)
      hCol1NoS (by rw [hCol1Auth, hAfterAuth, h0Frames]; rfl) (by rw [hCol1Auth, hAfterAuth]; exact h0Exp)
      (fun _ => by simp [poolMarketCodec])
  have h5WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 e5.state
      (updateBal (updateBal (updateBal (updateBal wInitBal wUser wCtrl 500) wPool wCtrl 1000) wCtrl wSwap 1000) wSwap wCtrl 150) :=
    hAfterWfB.of_other_contract_store h5NoS (by rw [h5Ttl, hCol1Ttl])
      (fun c ref => h5NoRef c ref (hCol1WfA.noRef c ref))
      fun s hS => by
        rw [h5Other s (by rw [hS]; decide), hCol1Other s (by rw [hS]; decide)]
  obtain ⟨e6, h6, h6Ctx, _, _, _, _, h6Other⟩ :=
    sacTransferOn_direct_ok wCtrl wUser 150 (by rw [h5Ctx, hCol1Ctx, hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact wCtx_permissive wCtrl wTokB) h5WfB
      (by rw [h5Auth, hCol1Auth, hAfterAuth, h0Frames]; rfl) (by rw [h5Auth, hCol1Auth, hAfterAuth, h0Frames])
      (by decide) rfl (by rw [h5Auth, hCol1Auth, hAfterAuth]; exact h0Exp)
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  let aOut : AccountPositionState := { wAccount with collateral := 2000, debt := 1000 }
  obtain ⟨e7, h7, _, _, _, _, _⟩ :=
    storageSetOn_ok e6 wCtrl controllerAccountCodec 9 aOut
      (by rw [h6Ctx, h5Ctx, hCol1Ctx, hGCtx, h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)
  obtain ⟨e8, h8, h8Store⟩ := emitEventOn_spec e7 wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0)
  have hColStep : collectCollateralDeposits wAddrs 1 (fun tok => sacBalOf tok e3.state.store wCtrl)
      [⟨wTokA, 2000, 2000, wMarket⟩] eAfterCb = ok ((2000, [colMkt1]), e5) := by
    unfold collectCollateralDeposits
    simp only [wAddrs, hBalAAfter, hBalA3, show (2000 : Int) - 0 = 2000 by decide,
      show decide ((0 : Int) < 2000 ∧ (2000 : Int) ≤ 2000) = true by decide,
      requireCond_true, hColTr, h5, colMkt1, collectCollateralDeposits, Int.add_zero, bind_ok]
  have hRefStep : refundListedAssets wAddrs (.contract wUser) (fun tok => sacBalOf tok e3.state.store wCtrl)
      [⟨wTokB, 150⟩] e5 = ok e6 := by
    unfold refundListedAssets
    have hB5 : sacBalOf wTokB e5.state.store wCtrl = 650 := by
      rw [sacBalOf_eq_of_slot_eq (h5Other _ (by decide)), sacBalOf_eq_of_slot_eq (hCol1Other _ (by decide)), hBalBAfter]
    simp only [wAddrs, hB5, hBalB3, show (650 : Int) - 500 = 150 by decide,
      show ((150 : Int) > 0) = true by decide, ↓reduceIte, h6, refundListedAssets, bind_ok]
  have hFlow : flashPositionMultiFlow wAddrs (.contract wUser) env0 req =
      ok ((aOut, debtMkt1, [colMkt1], 2000), e8) := by
    unfold flashPositionMultiFlow
    have hC0 : (req.debtMarket.isFlashloanable &&
        decide (0 < req.debtAmount ∧ req.debtAmount ≤ req.debtMarket.cash ∧
          req.receiverId ≠ wAddrs.poolId ∧ req.receiverId ≠ wAddrs.controllerId ∧
          (.contract wUser : StellarAsset.Address) ≠ .contract wAddrs.controllerId ∧
          req.collaterals ≠ [] ∧ (req.collaterals.map (·.tokenId)).Nodup ∧
          (req.refundAssets.map (·.tokenId)).Nodup ∧
          (∀ c ∈ req.collaterals, c.tokenId ∉ req.refundAssets.map (·.tokenId)) ∧
          (∀ c ∈ req.collaterals, 0 < c.minDeposit ∧ 0 ≤ c.delivered) ∧
          (∀ r ∈ req.refundAssets, 0 ≤ r.delivered) ∧
          0 < req.colPriceWad ∧ 0 < req.debtPriceWad)) = true := by
      unfold req wAddrs wMarket wSwap wPool wCtrl WAD; decide
    have hFg : withFlashGuard wAddrs e3 (fun eGuard => do
        let res ← HostBridge.invokeContract eGuard req.receiverId "execute_flash_position" []
          (do nestedTransferListToCtrl eGuard.ctx req.receiverId wAddrs.controllerId
                (List.map (fun c => (c.tokenId, c.delivered)) req.collaterals ++
                  List.map (fun r => (r.tokenId, r.delivered)) req.refundAssets)
              pure RuntimeVal.void)
        ok ((), res.2)) = ok ((), eAfterCb) :=
      withFlashGuard_ok hGetFg3 rfl hSetFg
        (by simp only [wAddrs, req, List.map, List.cons_append, List.nil_append, hCbInv, bind_ok]) hRemFg
    rw [hAuth0, bind_ok, hC0, requireCond_true, bind_ok]
    simp only [wAddrs]
    rw [show invokeTransferWriteEmit env0 wPool "pool_borrow" [StellarAsset.intValue 1000] wTokB
        (.contract wPool) (.contract wCtrl) 1000 poolMarketCodec ⟨1, wTokB⟩ debtMkt1
        "pool_flash_borrow" (StellarAsset.intValue 1000) = ok e2 from h2, bind_ok,
      show sacTransferOn e2 wTokB (.contract wCtrl) (.contract wSwap) 1000 = ok e3 from h3, bind_ok]
    have hFg' := hFg; dsimp only [wAddrs] at hFg'
    have hColStep' := hColStep; dsimp only [wAddrs] at hColStep'
    have hRefStep' := hRefStep; dsimp only [wAddrs] at hRefStep'
    rw [hFg', bind_ok_pair]
    simp only [req]
    rw [hColStep', bind_ok_pair2, hRefStep', bind_ok]
    have hOpen : decide (0 < ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState).collateral ∧
        0 < ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState).debt) = true := by unfold wAccount; decide
    have hHealth : isHealthyUsdWad ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState).collateral
        ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState).debt
        ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState).ltvBps WAD WAD 7 7 = true := by
      unfold isHealthyUsdWad assetUsdWad wAccount WAD BPS; decide
    rw [hOpen, requireCond_true, bind_ok, hHealth, requireCond_true, bind_ok]
    rw [show ({ wAccount with collateral := wAccount.collateral + 2000, debt := wAccount.debt + 1000 } :
        AccountPositionState) = aOut from by unfold aOut wAccount; simp]
    rw [show storageSetOn e6 wCtrl controllerAccountCodec 9 aOut = ok e7 from h7, bind_ok,
      show emitEventOn e7 wCtrl [.symbol "flash_position".toUTF8] (StellarAsset.intValue 0) = ok e8 from h8, bind_ok]
  have hSpec := flashPositionMultiFlow_conservation_and_refund_isolation wAddrs env0 e8 req
    aOut debtMkt1 [colMkt1] 2000 wAddrs.allParties wAddrs_distinct wTokB_disjoint
    (fun c hc => by simp [req] at hc; subst hc; exact wTokA_disjoint)
    (fun r hr => by simp [req] at hr; subst hr; exact wTokB_disjoint)
    (by unfold ProtocolAddrs.allParties wAddrs; decide)
    (by w_party) (by w_party) (by unfold req; w_party) (by w_party) hFlow
  simp only [req] at hSpec
  rw [show wAddrs.controllerId = wCtrl from rfl] at hSpec
  have hFgClear : e8.state.store ⟨wCtrl, .persistent, flashGuardCodec.encodeKey ()⟩ = none := by
    rw [h8Store.2.1, storageSetOn_preserves_other_slots h7 _ (by simp [flashGuardCodec, controllerAccountCodec]),
      h6Other _ (by decide), h5Other _ (by decide), hCol1Other _ (by decide)]
    simp [eAfterCb, afterCbStore, Storage.updateSlot]
  exact ⟨env0, aOut, debtMkt1, [colMkt1], 2000, e8, hBalB0, hFlow, rfl, rfl, rfl, hFgClear,
    by rw [hSpec.2.2.2.2.1, hBalB0],
    by rw [hSpec.2.2.2.2.2.1 ⟨wTokA, 2000, 2000, wMarket⟩ (by simp), hBalA0],
    hSpec.2.2.2.2.2.2.2.2.1 ⟨wTokA, 2000, 2000, wMarket⟩ (by simp),
    hSpec.2.2.2.2.2.2.2.1⟩

/-- Witness 11: `repayWithCollateralExpandedFlow` same-market net settlement (`400`) +
`close_position` zero-debt gate withdrawing residual `600` (`debt = 0, collateral = 0, cash = 49400`). -/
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
      aOut.collateral = 0 ∧ aOut.debt = 0 ∧
      colMktOut.cash = 49400 ∧ debtMktOut.totalBorrowed = 0 ∧
      sumBalances wTokB next.state.store wAddrs.fiveParties = sumBalances wTokB env.state.store wAddrs.fiveParties := by
  intro m0 a0 req env
  have hWfB0 := wStore_wellFormed wTokB (Or.inr rfl) env.state rfl rfl rfl
  have hAuth : HostBridge.requireAuth env (.contract wUser) = ok env :=
    requireAuth_direct_invoker env wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  let colMkt2 : PoolMarketState := { m0 with cash := m0.cash - 600, totalSupplied := m0.totalSupplied - 400 - 600 }
  let debtMkt1 : PoolMarketState := { m0 with totalBorrowed := m0.totalBorrowed - 400 }
  let aFinal : AccountPositionState := { a0 with collateral := 0, debt := 0 }
  obtain ⟨eW, hW, hWCtx, _, _, _, _, hWOther⟩ :=
    invokeTransferWriteEmit_direct_ok env wPool "withdraw_all" [StellarAsset.intValue 600]
      wUser 600 poolMarketCodec ⟨1, wTokB⟩ colMkt2 "pool_withdraw" (StellarAsset.intValue 600)
      (wCtx_permissive wCtrl wTokB) hWfB0 rfl rfl (by decide) rfl
      (by simp [env, wEnv, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire]) rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      (fun _ => by simp [poolMarketCodec])
  obtain ⟨e2, h2, _, _, _, _, _⟩ :=
    storageSetOn_ok eW wCtrl controllerAccountCodec 1 aFinal (by rw [hWCtx]; exact fun _ => rfl)
  let e3Ev := Events.publish e2.state.events wCtrl [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue 400)
  let e3 : EnvState := { e2 with state := { e2.state with events := e3Ev } }
  have h3 : emitEventOn e2 wCtrl [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue 400) = ok e3 := by
    unfold emitEventOn HostBridge.emitEvent withContractEnv withContractCtx; simp; rfl
  have hFlow : repayWithCollateralExpandedFlow wAddrs (.contract wUser) env req =
      ok ((aFinal, colMkt2, debtMkt1, 400), e3) := by
    unfold repayWithCollateralExpandedFlow
    have hC1 : decide (0 < req.colAmount ∧ req.colAmount ≤ req.account.collateral ∧ 0 < req.account.debt) = true := by
      unfold req a0 wAccount; decide
    have hClose : decide (req.colTokenId = req.debtTokenId ∧ req.swapRequested = false) = true := by decide
    have hHeal : ({ req.account with collateral := req.account.collateral - 400, debt := req.account.debt - 400 } :
        AccountPositionState).isHealthyLtv = true := by
      unfold req AccountPositionState.isHealthyLtv a0 wAccount BPS; decide
    have hDebt0 : decide (req.account.debt - 400 = 0 ∧ req.account.debtAlt = 0) = true := by
      unfold req a0 wAccount; decide
    have hWdLe : decide (req.account.collateral - 400 ≤ req.colMarket.cash) = true := by
      unfold req a0 m0 wMarket; decide
    rw [hAuth, bind_ok, hC1, requireCond_true, bind_ok]
    rw [show req.isSameMarket = true from rfl]; simp only [↓reduceIte]
    rw [hClose, requireCond_true, bind_ok]
    rw [show min req.colAmount req.account.debt = 400 from by unfold req a0; decide]
    rw [hHeal, requireCond_true, bind_ok]
    rw [show req.closePosition = true from rfl]; simp only [↓reduceIte]
    rw [hDebt0, requireCond_true, bind_ok, hWdLe, requireCond_true, bind_ok]
    rw [show req.account.collateral - 400 = 600 from by unfold req a0; decide]
    simp only [show ((600 : Int) > 0) = true by decide, ↓reduceIte]
    rw [show (
        { cash := req.colMarket.cash - 600,
          totalSupplied := req.colMarket.totalSupplied - 400 - 600,
          totalBorrowed := req.colMarket.totalBorrowed,
          revenue := req.colMarket.revenue,
          supplyIndex := req.colMarket.supplyIndex,
          borrowIndex := req.colMarket.borrowIndex,
          flashloanFeeBps := req.colMarket.flashloanFeeBps,
          isFlashloanable := req.colMarket.isFlashloanable } : PoolMarketState) =
      colMkt2 from by unfold req colMkt2 m0; simp]
    simp only [wAddrs, req]
    rw [hW, bind_ok, bind_ok_triple]
    rw [show ({ a0 with collateral := 0, debt := a0.debt - 400 } : AccountPositionState) = aFinal from by unfold aFinal a0; simp]
    rw [show ({ m0 with totalBorrowed := m0.totalBorrowed - 400 } : PoolMarketState) = debtMkt1 from rfl]
    rw [show storageSetOn eW wCtrl controllerAccountCodec 1 aFinal = ok e2 from h2, bind_ok,
      show emitEventOn e2 wCtrl [.symbol "repay_with_collateral".toUTF8] (StellarAsset.intValue 400) = ok e3 from h3, bind_ok]
  have hSpec := repayWithCollateralExpanded_same_market_zero_transfer_and_close_conservation wAddrs env e3 req
    aFinal colMkt2 debtMkt1 400 wAddrs_distinct wTokB_disjoint rfl rfl hFlow
  exact ⟨aFinal, colMkt2, debtMkt1, e3, hFlow, rfl, rfl, by unfold colMkt2 m0 wMarket; decide,
    by unfold debtMkt1 m0; decide, hSpec.2.2.2.2.2⟩

/-- Witness 12: `defindexWithdrawBoundedFlow` exact 1-stroop full exit (`requestedAmount = 1502`
half-up resolves to `actualPaid = 1501` floor, clearing `VaultAccount` and conserving 6-party SAC). -/
theorem defindexWithdrawBoundedFlow_one_stroop_nonvacuous :
    let req : DeFindexBoundedWithdrawRequest :=
      { accountId := 1, hubId := 1, tokenId := wTokB, principal := 1001,
        supplyIndex := 15 * 10^26, decScale := 1, requestedAmount := 1502,
        recipient := wUser, market := wMarket, account := { wAccount with collateral := 2000, debt := 0 } }
    ∃ env0 mOut aOut isFull actualPaid next,
      defindexWithdrawBoundedFlow wAddrs (.contract wUser) env0 req = ok ((mOut, aOut, isFull, actualPaid), next) ∧
      isFull = true ∧ actualPaid = 1501 ∧
      req.requestedAmount - 1 ≤ actualPaid ∧ actualPaid ≤ req.requestedAmount ∧
      next.state.store ⟨wDefx, .persistent, vaultAccountCodec.encodeKey (.contract wUser)⟩ = none ∧
      sumBalances wTokB next.state.store wAddrs.allParties = sumBalances wTokB env0.state.store wAddrs.allParties := by
  intro req
  let envBase := wEnv wDefx wUser "defindex_withdraw" []
  have hWfBase := wStore_wellFormed wTokB (Or.inr rfl) envBase.state rfl rfl rfl
  obtain ⟨env0, hSetV, h0Ctx, h0Auth, h0Ttl, h0NoS, h0Other⟩ :=
    storageSetOn_ok envBase wDefx vaultAccountCodec (.contract wUser) 1 (fun _ => rfl)
  have h0WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env0.state wInitBal :=
    wStorageSet_preserves_sac hWfBase h0NoS h0Ttl (by decide) (fun _ h => by simp [vaultAccountCodec] at h) h0Other
  have hAuth0 : HostBridge.requireAuth env0 (.contract wUser) = ok env0 :=
    requireAuth_direct_invoker env0 wUser h0NoS (by rw [h0Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  have hHalf : unscaleSupplyHalfUp 1001 (15 * 10^26) 1 = 1502 := by unfold unscaleSupplyHalfUp; decide
  have hFloor : unscaleSupplyFloor 1001 (15 * 10^26) 1 = 1501 := by unfold unscaleSupplyFloor; decide
  let mOut : PoolMarketState := { wMarket with cash := wMarket.cash - 1501, totalSupplied := wMarket.totalSupplied - 1501 }
  let aOut : AccountPositionState := { wAccount with collateral := 2000 - 1501, debt := 0 }
  obtain ⟨e2, h2, h2Ctx, _, _, _, _, _⟩ :=
    invokeTransferWriteEmit_direct_ok env0 wPool "withdraw" [StellarAsset.intValue 1501]
      wUser 1501 poolMarketCodec ⟨1, wTokB⟩ mOut "pool_withdraw" (StellarAsset.intValue 1501)
      (by rw [h0Ctx]; exact wCtx_permissive wDefx wTokB) h0WfB
      (by rw [h0Auth]; rfl) (by rw [h0Auth]; rfl) (by decide) rfl
      (by rw [h0Auth]; simp [envBase, wEnv, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire])
      (by rw [h0Auth]; simp [envBase, wEnv, wAuthWithGrants, SourceAccountAuth.State.pushFrame, InvokerAuth.pushTrackers, InvokerAuth.expire])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      (fun _ => by simp [poolMarketCodec])
  obtain ⟨e3, h3, h3Ctx, _, _, _, _⟩ :=
    storageSetOn_ok e2 wCtrl controllerAccountCodec 1 aOut (by rw [h2Ctx, h0Ctx]; exact fun _ => rfl)
  have hRemV := wStorageRemoveOn_ok e3 wDefx vaultAccountCodec (.contract wUser)
    (by rw [h3Ctx, h2Ctx, h0Ctx]; exact fun _ => rfl)
  let e4Store := Storage.updateSlot e3.state.store ⟨wDefx, .persistent, vaultAccountCodec.encodeKey (.contract wUser)⟩ none
  set e4 : EnvState := { e3 with state := { e3.state with store := e4Store } }
  obtain ⟨e5, h5, _⟩ := emitEventOn_spec e4 wDefx [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue 1501)
  have hFlow : defindexWithdrawBoundedFlow wAddrs (.contract wUser) env0 req = ok ((mOut, aOut, true, 1501), e5) := by
    unfold defindexWithdrawBoundedFlow
    dsimp only
    have hC1 : decide ((0 : Int) ≤ req.principal ∧ (0 : Int) ≤ req.supplyIndex ∧ (1 : Int) ≤ req.decScale) = true := by
      unfold req; decide
    have hFull : decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = true := by
      unfold req; rw [hHalf]; decide
    have hPaidEq : (if decide (req.requestedAmount = unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) then
        unscaleSupplyFloor req.principal req.supplyIndex req.decScale else req.requestedAmount) = 1501 := by
      simp only [hFull, ↓reduceIte]; exact hFloor
    have hC2 : decide ((0 : Int) < 1501 ∧ (1501 : Int) ≤ req.account.collateral ∧
        (1501 : Int) ≤ req.market.cash ∧ req.requestedAmount ≤ unscaleSupplyHalfUp req.principal req.supplyIndex req.decScale) = true := by
      unfold req wAccount wMarket; rw [hHalf]; decide
    have hHeal : aOut.isHealthyLtv = true := by unfold AccountPositionState.isHealthyLtv aOut wAccount BPS; decide
    rw [hAuth0, bind_ok, hC1, requireCond_true, bind_ok, hPaidEq, hC2, requireCond_true, bind_ok]
    rw [show ({ req.market with cash := req.market.cash - 1501, totalSupplied := req.market.totalSupplied - 1501 } : PoolMarketState) = mOut from rfl]
    rw [show invokeTransferWriteEmit env0 wAddrs.poolId "withdraw" [StellarAsset.intValue 1501] req.tokenId
        (.contract wAddrs.poolId) (.contract req.recipient) 1501 poolMarketCodec ⟨req.hubId, req.tokenId⟩
        mOut "pool_withdraw" (StellarAsset.intValue 1501) = ok e2 from h2, bind_ok]
    rw [show ({ req.account with collateral := req.account.collateral - 1501 } : AccountPositionState) = aOut from rfl, hHeal, requireCond_true, bind_ok]
    rw [show storageSetOn e2 wAddrs.controllerId controllerAccountCodec req.accountId aOut = ok e3 from h3, bind_ok]
    simp only [hFull, ↓reduceIte]
    rw [show storageRemoveOn e3 wAddrs.defindexId vaultAccountCodec (.contract wUser) = ok e4 from hRemV, bind_ok]
    rw [show emitEventOn e4 wAddrs.defindexId [.symbol "defindex_withdraw".toUTF8] (StellarAsset.intValue 1501) = ok e5 from h5, bind_ok]
  have hSpec := defindexWithdrawBoundedFlow_one_stroop_and_conservation wAddrs (.contract wUser) (.contract wSwap)
    env0 e5 req mOut aOut true 1501 wAddrs_distinct wTokB_disjoint (by simp [req, ProtocolAddrs.allParties, wAddrs]) (by decide) hFlow
  exact ⟨env0, mOut, aOut, true, 1501, e5, hFlow, rfl, rfl, by unfold req; decide, by unfold req; decide,
    hSpec.2.2.2.1 rfl, hSpec.2.2.2.2.2⟩

/-- Witness 13: multi-step `noExternalDrain_trace_induction` across `.supply` (`1000` `wTokB`) followed
by `.borrow` (`500` `wTokB`), establishing `GlobalSolvencyInv` preservation, pool/router/controller reserve
non-drain, and untouched external account (`aid = 99`) isolation. -/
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
      runProtocolTrace st0 steps = ok stN ∧
      GlobalSolvencyInv stN ∧
      (stN.markets wTokB).cash = 50500 ∧
      sacBalOf wTokB stN.env.state.store wPool = 50500 ∧
      stN.routerReserved wTokB ≤ sacBalOf wTokB stN.env.state.store wSwap ∧
      stN.preExistingCtrl wTokB ≤ sacBalOf wTokB stN.env.state.store wCtrl ∧
      stN.accounts 99 = st0.accounts 99 := by
  intro env0 st0 reqS m1 a1 reqB steps
  have hInv0 : GlobalSolvencyInv st0 := by
    refine ⟨wAddrs_distinct, by unfold st0 wTokA wTokB; decide, fun t ht => ?_, fun t ht => ?_, fun t ht => ?_, fun t ht => ?_, fun _ => ?_⟩
    · simp only [st0, List.mem_cons, List.mem_nil_iff, or_false] at ht
      rcases ht with rfl | rfl <;> [exact wTokA_disjoint; exact wTokB_disjoint]
    · simp only [st0, List.mem_cons, List.mem_nil_iff, or_false] at ht
      have hBal : sacBalOf t env0.state.store wPool = 50000 := by
        simpa [env0, wEnv, wInitBal, wUser, wPool] using wStore_sacBal_tok t ht wPool (Or.inr (Or.inl rfl))
      simp only [st0, wAddrs, wMarket] at hBal ⊢; rw [hBal]; decide
    · simp only [st0, List.mem_cons, List.mem_nil_iff, or_false] at ht
      have hBal : sacBalOf t env0.state.store wSwap = 50000 := by
        simpa [env0, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using wStore_sacBal_tok t ht wSwap (Or.inr (Or.inr (Or.inr (Or.inl rfl))))
      simp only [st0, wAddrs] at hBal ⊢; rw [hBal]; decide
    · simp only [st0, List.mem_cons, List.mem_nil_iff, or_false] at ht
      have hBal : sacBalOf t env0.state.store wCtrl = 0 := by
        simpa [env0, wEnv, wInitBal, wUser, wPool, wCtrl, wSwap] using wStore_sacBal_tok t ht wCtrl (Or.inr (Or.inr (Or.inl rfl)))
      simp only [st0, wAddrs] at hBal ⊢; rw [hBal]
    · simp only [st0, wAccount]; decide
  have hWfB0 := wStore_wellFormed wTokB (Or.inr rfl) env0.state rfl rfl rfl
  have hAuth0 : HostBridge.requireAuth env0 (.contract wUser) = ok env0 :=
    requireAuth_direct_invoker env0 wUser rfl rfl (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  obtain ⟨s1, hS1, hS1Ctx, hS1WfB, hS1Auth, hS1Ttl, hS1NoS, _⟩ :=
    sacTransferOn_grant_ok wUser wPool 1000 (wCtx_permissive wCtrl wTokB) hWfB0
      rfl rfl (by decide) (by decide) (wTransferGrant wTokB wUser wPool 1000) rfl rfl rfl
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
  obtain ⟨s2, hS2, hS2Ctx, hS2Auth, hS2Ttl, hS2NoS, hS2NoRef, hS2Other⟩ :=
    invokeWriteEmit_ok s1 wPool "supply" [StellarAsset.intValue 1000] poolMarketCodec ⟨1, wTokB⟩ m1
      "pool_supply" (StellarAsset.intValue 1000) (by rw [hS1Ctx]; exact fun _ => rfl)
      hS1NoS (by rw [hS1Auth]; rfl) (by rw [hS1Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending])
      (fun _ => by simp [poolMarketCodec])
  obtain ⟨s3, hS3, hS3Ctx, hS3Auth, hS3Ttl, hS3NoS, hS3Other⟩ :=
    storageSetOn_ok s2 wCtrl controllerAccountCodec 1 a1 (by rw [hS2Ctx, hS1Ctx]; exact fun _ => rfl)
  let env1Ev := Events.publish s3.state.events wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000)
  let env1 : EnvState := { s3 with state := { s3.state with events := env1Ev } }
  have hS4 : emitEventOn s3 wCtrl [.symbol "ctrl_supply".toUTF8] (StellarAsset.intValue 1000) = ok env1 := by
    unfold emitEventOn HostBridge.emitEvent withContractEnv withContractCtx; simp [env1, env1Ev]; rfl
  have hSup : controllerSupplyFlow wAddrs (.contract wUser) env0 reqS = ok ((m1, a1), env1) := by
    unfold controllerSupplyFlow
    have hPos : decide ((0 : Int) < reqS.amount) = true := by unfold reqS; decide
    simp only [reqS, wAddrs] at hS1 hS2 hS3 hS4 ⊢
    rw [hAuth0, bind_ok, hPos, requireCond_true, bind_ok, hS1, bind_ok, hS2, bind_ok, hS3, bind_ok, hS4, bind_ok]
  let st1 : ProtocolState := { st0 with env := env1, markets := updateFn st0.markets wTokB m1, accounts := updateFn st0.accounts 1 a1 }
  have hStep1 : stepProtocol st0 (.supply reqS) = ok st1 := by
    unfold stepProtocol; dsimp only; simp only [st0]
    have hC : decide (reqS.tokenId ∈ [wTokA, wTokB] ∧ reqS.hubId = 1 ∧ reqS.accountId < 2^64 ∧
        reqS.market = wMarket ∧ reqS.account = wAccount) = true := by
      simp [reqS]
    simp only [hC, requireCond_true, bind_ok]
    rw [show controllerSupplyFlow wAddrs (.contract wAddrs.userId) env0 reqS = ok ((m1, a1), env1) from hSup, bind_ok]; rfl
  have hE1Auth : env1.state.auth = s3.state.auth := rfl
  have hE1Ctx : env1.ctx = s3.ctx := rfl
  have hE1NoS : env1.state.signedAuthorization = none := hS3NoS.trans hS2NoS
  have hE1WfB : WellFormedSacToken wTokB wAddrs.allParties 600000 env1.state (updateBal wInitBal wUser wPool 1000) := by
    refine hS1WfB.of_other_contract_store hE1NoS (by change s3.state.contractTtl = s1.state.contractTtl; rw [hS3Ttl, hS2Ttl]) ?_ ?_
    · intro cid ref
      change s3.state.store _ = none
      rw [hS3Other _ (by intro h; injection h with _ _ hK; simp [controllerAccountCodec] at hK)]
      exact hS2NoRef cid ref (hS1WfB.noRef cid ref)
    · intro slot hS
      change s3.state.store slot = s1.state.store slot
      rw [hS3Other _ (fun h => (by decide : wTokB ≠ wCtrl) (by rw [← hS, h])),
        hS2Other _ (fun h => (by decide : wTokB ≠ wPool) (by rw [← hS, h]))]
  have hAuth1 : HostBridge.requireAuth env1 (.contract wUser) = ok env1 :=
    requireAuth_direct_invoker env1 wUser hE1NoS (by rw [hE1Auth, hS3Auth, hS2Auth, hS1Auth]; rfl)
      (by simp [Auth.Invocation.isContractCall, Auth.creationFrameMarker]) rfl
  let m2 : PoolMarketState := { m1 with cash := m1.cash - 500, totalBorrowed := m1.totalBorrowed + 500 }
  let a2 : AccountPositionState := { a1 with debt := a1.debt + 500 }
  obtain ⟨b2, hB2, hB2Ctx, _, hB2Auth, _, _, _⟩ :=
    invokeTransferWriteEmit_direct_ok env1 wPool "borrow" [StellarAsset.intValue 500]
      wUser 500 poolMarketCodec ⟨1, wTokB⟩ m2 "pool_borrow" (StellarAsset.intValue 500)
      (by rw [hE1Ctx, hS3Ctx, hS2Ctx, hS1Ctx]; exact wCtx_permissive wCtrl wTokB) hE1WfB
      (by rw [hE1Auth, hS3Auth, hS2Auth, hS1Auth]; rfl) (by rw [hE1Auth, hS3Auth, hS2Auth, hS1Auth]; rfl)
      (by decide) rfl
      (by rw [hE1Auth, hS3Auth, hS2Auth, hS1Auth]; simp [InvokerAuth.expire, InvokerAuth.Tracker.pending])
      (by rw [hE1Auth, hS3Auth, hS2Auth, hS1Auth]; simp [InvokerAuth.pushTrackers, InvokerAuth.expire, InvokerAuth.Tracker.pending, InvokerAuth.Tracker.push, Auth.Tracker.push])
      (by w_party) (by w_party) (by decide) (by decide) (by w_fits) (by w_fits) (by w_fits)
      (fun _ => by simp [poolMarketCodec])
  obtain ⟨b3, hB3, _, _, _, _, _⟩ :=
    storageSetOn_ok b2 wCtrl controllerAccountCodec 1 a2 (by rw [hB2Ctx, hE1Ctx, hS3Ctx, hS2Ctx, hS1Ctx]; exact fun _ => rfl)
  let env2Ev := Events.publish b3.state.events wCtrl [.symbol "ctrl_borrow".toUTF8] (StellarAsset.intValue 500)
  let env2 : EnvState := { b3 with state := { b3.state with events := env2Ev } }
  have hB4 : emitEventOn b3 wCtrl [.symbol "ctrl_borrow".toUTF8] (StellarAsset.intValue 500) = ok env2 := by
    unfold emitEventOn HostBridge.emitEvent withContractEnv withContractCtx; simp [env2, env2Ev]; rfl
  have hBor : controllerBorrowFlow wAddrs (.contract wUser) env1 reqB = ok ((m2, a2), env2) := by
    unfold controllerBorrowFlow poolOutControllerFlow
    have hC : decide ((0 : Int) < reqB.amount ∧ reqB.amount ≤ reqB.market.cash) = true := by unfold reqB m1 wMarket; decide
    have hHeal : a2.isHealthyLtv = true := by unfold AccountPositionState.isHealthyLtv a2 a1 wAccount BPS; decide
    simp only [reqB, wAddrs] at hB2 hB3 hB4 ⊢
    rw [hAuth1, bind_ok, hC, requireCond_true, bind_ok, hB2, bind_ok]
    rw [show ({ m1 with cash := m1.cash - 500, totalBorrowed := m1.totalBorrowed + 500 } : PoolMarketState) = m2 from rfl]
    rw [show ({ a1 with debt := a1.debt + 500 } : AccountPositionState) = a2 from rfl, hHeal, requireCond_true, bind_ok,
      hB3, bind_ok, hB4, bind_ok]
  let st2 : ProtocolState := { st1 with env := env2, markets := updateFn st1.markets wTokB m2, accounts := updateFn st1.accounts 1 a2 }
  have hStep2 : stepProtocol st1 (.borrow (.contract wUser) reqB) = ok st2 := by
    unfold stepProtocol; dsimp only; simp only [st1, st0]
    have hC : decide (reqB.tokenId ∈ [wTokA, wTokB] ∧ reqB.hubId = 1 ∧ reqB.accountId < 2^64 ∧
        reqB.market = updateFn (fun _ => wMarket) wTokB m1 reqB.tokenId ∧
        reqB.account = updateFn (fun _ => wAccount) 1 a1 reqB.accountId ∧
        reqB.recipient ≠ wAddrs.poolId ∧ reqB.recipient ≠ wAddrs.controllerId ∧
        reqB.recipient ≠ wAddrs.swapAggregatorId ∧ reqB.recipient ∈ wAddrs.fiveParties) = true := by
      simp only [reqB, updateFn, ↓reduceIte, ProtocolAddrs.fiveParties, wAddrs]
      exact decide_eq_true ⟨by simp, trivial, by decide, trivial, trivial, by decide, by decide, by decide, by simp⟩
    simp only [hC, requireCond_true, bind_ok]
    rw [show controllerBorrowFlow wAddrs (.contract wUser) env1 reqB = ok ((m2, a2), env2) from hBor, bind_ok]; rfl
  have hTrace : runProtocolTrace st0 steps = ok st2 := by
    unfold steps runProtocolTrace; rw [hStep1, bind_ok]; unfold runProtocolTrace; rw [hStep2, bind_ok]; rfl
  have hInd := noExternalDrain_trace_induction st0 st2 steps hInv0 hTrace
  have hPoolBal : sacBalOf wTokB st2.env.state.store wPool = 50500 := by
    have hE2 := (invokeTransferWriteEmit_spec (by decide) hB2).2.2.2.1 (by decide)
    have hB1 : sacBalOf wTokB env1.state.store wPool = 51000 := by
      change sacBalOf wTokB s3.state.store wPool = 51000
      rw [sacBalOf_eq_of_slot_eq (hS3Other _ (by decide)), sacBalOf_eq_of_slot_eq (hS2Other _ (by decide))]
      have hE1 := (sacTransferOn_balance_effect hS1).2.2 (by decide)
      have hB0Pool : sacBalOf wTokB env0.state.store wPool = 50000 := by
        simpa [env0, wEnv, wInitBal, wUser, wPool] using
          wStore_sacBal_tok wTokB (Or.inr rfl) wPool (Or.inr (Or.inl rfl))
      rw [hE1.2.1, hB0Pool]; decide
    have hB3Store : b3.state.store ⟨wTokB, .persistent, SacContractBalance.key wPool⟩ =
        b2.state.store ⟨wTokB, .persistent, SacContractBalance.key wPool⟩ :=
      storageSetOn_preserves_other_slots hB3 _ (by decide)
    change sacBalOf wTokB b3.state.store wPool = 50500
    rw [sacBalOf_eq_of_slot_eq hB3Store, hE2.1, hB1]; decide
  have hUnt : ∀ s ∈ steps, s.touchesAccount 99 = false := by
    intro s hs; simp only [steps, List.mem_cons, List.mem_nil_iff, or_false] at hs
    rcases hs with rfl | rfl <;> simp [ProtocolStep.touchesAccount, reqS, reqB]
  exact ⟨st2, hTrace, hInd.1, by simp [st2, updateFn, m2, m1, wMarket], hPoolBal,
    (hInd.2.2.2.2.1 wTokB (by simp [st0])).2.2.1,
    (hInd.2.2.2.2.1 wTokB (by simp [st0])).2.2.2.1,
    (hInd.2.2.2.2.2 99 (by decide) hUnt).1⟩

end NonVacuity

end SorobanBridge.ProtocolFlows

#assert_module_standard_axioms
