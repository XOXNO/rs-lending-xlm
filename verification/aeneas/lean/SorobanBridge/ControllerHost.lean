import SorobanLean.SDK.StorageCodecs
import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import SorobanLeanAeneas.Tactics
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.HealthAfterPlan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Validate
import ControllerAeneas.Proofs.NegativeAndCredit
import Audit

/-! # ControllerAeneas ↔ SorobanLean Host Arithmetic & Full Liquidation Invariant Chain -/

namespace SorobanBridge.ControllerHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host SorobanLean.SDK SorobanLeanAeneas SorobanLeanAeneas.Tactics
open controller_aeneas

section I256Equiv

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_soroban_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt := HostBridge.I256.from_i128_eq_sdk i

theorem to_i128_eq_bridge (v : Int) :
    aeneas_soroban_shim.I256.to_i128 v = HostBridge.I256.to_i128 v := rfl

theorem add_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.add lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.add_eq_host lhs rhs

theorem sub_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.sub lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.sub_eq_host lhs rhs

theorem mul_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.mul lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  HostBridge.I256.mul_eq_host lhs rhs

theorem div_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.div lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) := HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) := HostBridge.I256.rem_eq_host lhs rhs

end I256Equiv

theorem sacTransfer_self_preserves_balance {env next : EnvState}
    {who : StellarAsset.Address} {amt before : Int}
    (hTransfer : HostBridge.sacTransfer env who who amt = ok next)
    (hBefore : StellarAsset.rawBalance env.ctx env.state who = .ok (before, env.state)) :
    0 ≤ amt ∧ 0 ≤ before ∧
      ∃ afterState, StellarAsset.rawBalance next.ctx next.state who = .ok (before, afterState) :=
  SacConservation.sacTransfer_self_preserves_balance hTransfer hBefore

private def encodeSupplyPos (p : types.HubAssetKey × types.AccountPositionRaw) : RuntimeVal :=
  .vector [ .u32 p.1.hub_id.bv, .u64 (BitVec.ofNat 64 p.1.asset),
    .int128 .signed p.2.scaled_amount.bv, .u32 p.2.liquidation_threshold.bv,
    .u32 p.2.liquidation_bonus.bv, .u32 p.2.loan_to_value.bv, .u32 p.2.liquidation_fees.bv ]

private def decodeSupplyPos : RuntimeVal → Except HostError (types.HubAssetKey × types.AccountPositionRaw)
  | .vector [.u32 hid, .u64 ast, .int128 .signed sa, .u32 lt, .u32 lb, .u32 ltv, .u32 lf] =>
    .ok ({ hub_id := ⟨hid⟩, asset := ast.toNat },
      { scaled_amount := ⟨sa⟩, liquidation_threshold := ⟨lt⟩,
        liquidation_bonus := ⟨lb⟩, loan_to_value := ⟨ltv⟩, liquidation_fees := ⟨lf⟩ })
  | _ => .error HostError.unexpectedType

private def encodeDebtPos (p : types.HubAssetKey × types.DebtPositionRaw) : RuntimeVal :=
  .vector [.u32 p.1.hub_id.bv, .u64 (BitVec.ofNat 64 p.1.asset), .int128 .signed p.2.scaled_amount.bv]

private def decodeDebtPos : RuntimeVal → Except HostError (types.HubAssetKey × types.DebtPositionRaw)
  | .vector [.u32 hid, .u64 ast, .int128 .signed sa] =>
    .ok ({ hub_id := ⟨hid⟩, asset := ast.toNat }, { scaled_amount := ⟨sa⟩ })
  | _ => .error HostError.unexpectedType

def accountCodec : Storage.Codec Nat RuntimeVal types.Account RuntimeVal HostError where
  encodeKey accountId := StorageCodecs.taggedKey "Account" [.u64 (BitVec.ofNat 64 accountId)]
  encodeValue acc := .vector [ .u64 (BitVec.ofNat 64 acc.owner), .u32 acc.spoke_id.bv,
    .vector (acc.supply_positions.map encodeSupplyPos), .vector (acc.borrow_positions.map encodeDebtPos) ]
  decodeValue
    | .vector [.u64 owner, .u32 spoke, .vector sups, .vector debts] => do
      let supply_positions ← sups.mapM decodeSupplyPos
      let borrow_positions ← debts.mapM decodeDebtPos
      return { owner := owner.toNat, spoke_id := ⟨spoke⟩, supply_positions, borrow_positions }
    | _ => .error HostError.unexpectedType

theorem accountCodec_key_ne_sac_key (accountId : Nat) (owner : Auth.ContractId) :
    accountCodec.encodeKey accountId ≠ SacContractBalance.key owner :=
  StorageCodecs.tagged_ne_sacBalanceKey "Account" _ owner (by decide)

theorem accountCodec_slot_ne_sac_slot (ctx : LedgerState.StorageContext)
    (accountId : Nat) (owner : Auth.ContractId) :
    ctx.slot .persistent (accountCodec.encodeKey accountId) ≠
      ctx.slot .persistent (SacContractBalance.key owner) :=
  fun h => accountCodec_key_ne_sac_key accountId owner (congrArg Storage.Slot.key h)

def AccountHandlesFit (acc : types.Account) : Prop :=
  acc.owner < 2^64 ∧
  (∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)), p.1.asset < 2^64) ∧
  (∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)), p.1.asset < 2^64)

private theorem except_mapM_roundtrip {α β E : Type} (enc : α → β) (dec : β → Except E α)
    (P : α → Prop) (h1 : ∀ p, P p → dec (enc p) = .ok p) :
    ∀ l : List α, (∀ p ∈ l, P p) → (l.map enc).mapM dec = .ok l
  | [], _ => rfl
  | p :: tl, hl => by
    simp [List.mapM_cons, h1 p (hl p (by simp)),
      except_mapM_roundtrip enc dec P h1 tl (fun q hq => hl q (by simp [hq])),
      Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem accountCodec_roundtrip (acc : types.Account) (hOwner : acc.owner < 2^64)
    (hSup : ∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)), p.1.asset < 2^64)
    (hDebt : ∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)), p.1.asset < 2^64) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc := by
  have hSupMap := except_mapM_roundtrip encodeSupplyPos decodeSupplyPos (fun p => p.1.asset < 2^64)
    (fun ⟨⟨_, _⟩, ⟨_, _, _, _, _⟩⟩ hp => by
      dsimp only at hp; simp only [encodeSupplyPos, decodeSupplyPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp])
  have hDebtMap := except_mapM_roundtrip encodeDebtPos decodeDebtPos (fun p => p.1.asset < 2^64)
    (fun ⟨⟨_, _⟩, ⟨_⟩⟩ hp => by
      dsimp only at hp; simp only [encodeDebtPos, decodeDebtPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp])
  rcases acc with ⟨owner, spoke, sups, debts⟩
  simp only [accountCodec, hSupMap sups hSup, hDebtMap debts hDebt,
    BitVec.toNat_ofNat, Nat.mod_eq_of_lt hOwner, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem accountCodec_roundtrip_of_handlesFit {acc : types.Account} (hFit : AccountHandlesFit acc) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc :=
  accountCodec_roundtrip acc hFit.1 hFit.2.1 hFit.2.2

def hubAssetKeyBEq (a b : types.HubAssetKey) : Bool :=
  decide (a.hub_id = b.hub_id ∧ a.asset = b.asset)

theorem hubAssetKeyBEq_eq_true_iff (a b : types.HubAssetKey) :
    hubAssetKeyBEq a b = true ↔ a = b := by
  rcases a with ⟨ha, aa⟩; rcases b with ⟨hb, ab⟩; simp [hubAssetKeyBEq]

def plannedRepayAmountForAsset (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Int :=
  ((repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset))).map (·.amount.val)).sum

def deriveRepayTransferAmount (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Result Int :=
  if repaid.isEmpty then fail .assertionFailure
  else if repaid.all (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) then
    ok (repaid.foldl (fun acc e => acc + e.amount.val) 0)
  else fail .assertionFailure

private theorem foldl_add_eq_acc_add_map_sum {α : Type} (f : α → Int) :
    ∀ (l : List α) (acc : Int), l.foldl (fun a x => a + f x) acc = acc + (l.map f).sum
  | [], acc => by simp
  | x :: tl, acc => by
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [foldl_add_eq_acc_add_map_sum f tl (acc + f x)]; omega

theorem deriveRepayTransferAmount_spec (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) (amt : Int)
    (h : deriveRepayTransferAmount repaid repayAsset = ok amt) :
    amt = repaid.foldl (fun acc e => acc + e.amount.val) 0 ∧
    amt = ControllerAeneas.Proofs.amtSum repaid ∧
    amt = plannedRepayAmountForAsset repaid repayAsset ∧
    0 < amt ∧
    (∀ e ∈ repaid, e.hub_asset.asset = repayAsset) ∧
    (∀ e ∈ repaid, 0 < e.amount.val) ∧
    (∃ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val) := by
  unfold deriveRepayTransferAmount at h
  by_cases hEmp : repaid.isEmpty = true
  · simp [hEmp, Result.fail_eq_vis] at h
  · simp only [hEmp, Bool.false_eq_true, ↓reduceIte] at h
    by_cases hAll : repaid.all (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) = true
    · simp only [hAll, ↓reduceIte, ok.injEq] at h; subst h
      have hNe : repaid ≠ [] := fun hNil => hEmp (by simp [hNil])
      have hAllProp : ∀ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val :=
        fun e he => by simpa using List.all_eq_true.mp hAll e he
      have hFoldEqSum : repaid.foldl (fun acc e => acc + e.amount.val) 0 = (repaid.map (·.amount.val)).sum := by
        simpa using foldl_add_eq_acc_add_map_sum (fun e : types.RepayEntry => e.amount.val) repaid 0
      have hFiltEq : repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset)) = repaid :=
        List.filter_eq_self.mpr fun e he => by simp [(hAllProp e he).1]
      obtain ⟨e0, he0⟩ := List.exists_mem_of_ne_nil repaid hNe
      have hPosSum : 0 < (repaid.map (·.amount.val)).sum := by
        have hle := List.single_le_sum (by simp only [List.mem_map]; rintro _ ⟨e, he, rfl⟩; exact (hAllProp e he).2.le)
          e0.amount.val (List.mem_map.mpr ⟨e0, he0, rfl⟩)
        linarith [(hAllProp e0 he0).2]
      exact ⟨rfl, hFoldEqSum, by unfold plannedRepayAmountForAsset; rw [hFiltEq, hFoldEqSum],
        hFoldEqSum ▸ hPosSum, fun e he => (hAllProp e he).1, fun e he => (hAllProp e he).2,
        ⟨e0, he0, hAllProp e0 he0⟩⟩
    · rw [ite_eq_right hAll] at h; simp [Result.fail_eq_vis] at h

theorem deriveRepayTransferAmount_nil_fail (repayAsset : aeneas_soroban_shim.Address) :
    deriveRepayTransferAmount [] repayAsset = fail .assertionFailure := rfl

theorem deriveRepayTransferAmount_unsettled_asset_fail
    (repaid : List types.RepayEntry) (repayAsset : aeneas_soroban_shim.Address)
    (hUnsettled : ∃ e ∈ repaid, e.hub_asset.asset ≠ repayAsset) :
    deriveRepayTransferAmount repaid repayAsset = fail .assertionFailure := by
  obtain ⟨e, he, hNe⟩ := hUnsettled
  have hNotEmp : repaid.isEmpty = false := by cases repaid with | nil => simp at he | cons _ _ => rfl
  have hAllFalse : repaid.all (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) = false := by
    cases hAll : repaid.all (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) with
    | false => rfl
    | true => exact absurd (by simpa using (List.all_eq_true.mp hAll e he) : _ ∧ _).1 hNe
  unfold deriveRepayTransferAmount; rw [hNotEmp, hAllFalse]; rfl

def seizedScaledForKey (scaledSeized : List types.SeizeEntry) (k : types.HubAssetKey) : Int :=
  ((scaledSeized.filter (fun s => hubAssetKeyBEq s.hub_asset k)).map (·.scaled_amount.val)).sum

def repaidAmountForKey (repaid : List types.RepayEntry) (k : types.HubAssetKey) : Int :=
  ((repaid.filter (fun r => hubAssetKeyBEq r.hub_asset k)).map (·.amount.val)).sum

theorem seizedScaledForKey_eq_zero_of_not_mem (scaledSeized : List types.SeizeEntry)
    (k : types.HubAssetKey) (hNotMem : k ∉ scaledSeized.map (fun s => s.hub_asset)) :
    seizedScaledForKey scaledSeized k = 0 := by
  unfold seizedScaledForKey
  rw [List.filter_eq_nil_iff.mpr fun s hs hEq =>
    hNotMem (List.mem_map.mpr ⟨s, hs, (hubAssetKeyBEq_eq_true_iff s.hub_asset k).mp hEq⟩)]; rfl

theorem seizedScaledForKey_eq_of_mem_nodup (scaledSeized : List types.SeizeEntry)
    (hNodup : (scaledSeized.map (fun s => s.hub_asset)).Nodup)
    (s : types.SeizeEntry) (hs : s ∈ scaledSeized) :
    seizedScaledForKey scaledSeized s.hub_asset = s.scaled_amount.val := by
  unfold seizedScaledForKey
  induction scaledSeized with
  | nil => simp at hs
  | cons x tl ih =>
    rw [List.map_cons, List.nodup_cons] at hNodup
    rcases List.mem_cons.mp hs with rfl | htl
    · have hNil : tl.filter (fun y => hubAssetKeyBEq y.hub_asset s.hub_asset) = [] :=
        List.filter_eq_nil_iff.mpr fun y hy hEq =>
          hNodup.1 (List.mem_map.mpr ⟨y, hy, (hubAssetKeyBEq_eq_true_iff _ _).mp hEq⟩)
      simp [(hubAssetKeyBEq_eq_true_iff _ _).mpr rfl, hNil]
    · have hNe : hubAssetKeyBEq x.hub_asset s.hub_asset = false := by
        cases hB : hubAssetKeyBEq x.hub_asset s.hub_asset with
        | false => rfl
        | true => exact absurd (((hubAssetKeyBEq_eq_true_iff _ _).mp hB) ▸ List.mem_map_of_mem htl) hNodup.1
      simp [hNe, ih hNodup.2 htl]

def computeDebtBurn (t ib : Int) (dec : Nat) (repayAmt : Int) : Int :=
  if repayAmt ≤ 0 then 0
  else if ControllerAeneas.Proofs.clD (t * ib) (10^27 * 10^(27 - dec)) ≤ repayAmt then t
  else repayAmt * 10^(27 - dec) * 10^27 / ib

theorem computeDebtBurn_bounds (t ib : Int) (dec : Nat) (repayAmt : Int)
    (ht : 0 ≤ t) (hib : 0 < ib) :
    0 ≤ computeDebtBurn t ib dec repayAmt ∧ computeDebtBurn t ib dec repayAmt ≤ t := by
  unfold computeDebtBurn
  split
  · exact ⟨le_refl _, ht⟩
  · split
    · exact ⟨ht, le_refl _⟩
    · have hDPos : (0 : Int) < 10^27 * 10^(27 - dec) := by positivity
      have hNumNonneg : 0 ≤ repayAmt * 10^(27 - dec) * 10^27 := by
        have : (0 : Int) ≤ 10^(27 - dec) := by positivity
        nlinarith
      have hClBounds := ControllerAeneas.Proofs.sz_clD_bounds (t * ib) (10^27 * 10^(27 - dec)) hDPos
      have hMulLt : repayAmt * (10^27 * 10^(27 - dec)) < t * ib := by
        have := mul_le_mul_of_nonneg_right
          (show repayAmt ≤ ControllerAeneas.Proofs.clD (t * ib) (10^27 * 10^(27 - dec)) - 1 by omega) hDPos.le
        linarith
      exact ⟨Int.ediv_nonneg hNumNonneg hib.le,
        ControllerAeneas.Proofs.sz_div_le_of _ _ _ hib (by nlinarith)⟩

def applySupplyPos (scaledSeized : List types.SeizeEntry)
    (entry : types.HubAssetKey × types.AccountPositionRaw) :
    Result (types.HubAssetKey × types.AccountPositionRaw) :=
  let delta := seizedScaledForKey scaledSeized entry.1
  if decide (0 ≤ delta ∧ delta ≤ entry.2.scaled_amount.val) then
    if delta = 0 then ok (entry.1, entry.2)
    else match IScalar.tryMkOpt .I128 (entry.2.scaled_amount.val - delta) with
      | some nextScaled => ok (entry.1, { entry.2 with scaled_amount := nextScaled })
      | none => fail .integerOverflow
  else fail .assertionFailure

private def resultMapM {α β : Type} (f : α → Result β) : List α → Result (List β)
  | [] => ok []
  | x :: xs => do let y ← f x; let ys ← resultMapM f xs; ok (y :: ys)

private theorem resultMapM_forall2 {α β : Type} {f : α → Result β} {R : α → β → Prop}
    (hf : ∀ a b, f a = ok b → R a b) :
    ∀ xs ys, resultMapM f xs = ok ys → List.Forall₂ R xs ys
  | [], ys, h => by simp only [resultMapM, ok.injEq] at h; subst h; exact .nil
  | x :: xs, ys, h => by
    unfold resultMapM at h
    obtain ⟨y, hy, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨ys', hys', hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    simp only [ok.injEq] at hRet; subst hRet
    exact .cons (hf x y hy) (resultMapM_forall2 hf xs ys' hys')

def applySupplySeizures
    (sups : List (types.HubAssetKey × types.AccountPositionRaw))
    (scaledSeized : List types.SeizeEntry) :
    Result (List (types.HubAssetKey × types.AccountPositionRaw)) :=
  if scaledSeized.all (fun s => decide (0 ≤ s.scaled_amount.val) &&
      sups.any (fun e => hubAssetKeyBEq e.1 s.hub_asset)) then
    resultMapM (applySupplyPos scaledSeized) sups
  else fail .assertionFailure

def applyDebtPos (repaid : List types.RepayEntry)
    (entry : types.HubAssetKey × types.DebtPositionRaw) :
    Result (types.HubAssetKey × types.DebtPositionRaw) :=
  match repaid.filter (fun r => hubAssetKeyBEq r.hub_asset entry.1) with
  | [] => if decide (0 ≤ entry.2.scaled_amount.val) then ok (entry.1, entry.2) else fail .assertionFailure
  | r :: rest =>
    let repayAmt := ((r :: rest).map (·.amount.val)).sum
    let ib := r.market_index.borrow_index.val
    let dec := r.feed.asset_decimals.val
    if decide (0 ≤ entry.2.scaled_amount.val ∧ 0 ≤ repayAmt ∧ 0 < ib ∧ dec ≤ 18) then
      let burn := computeDebtBurn entry.2.scaled_amount.val ib dec repayAmt
      if decide (0 ≤ burn ∧ burn ≤ entry.2.scaled_amount.val) then
        match IScalar.tryMkOpt .I128 (entry.2.scaled_amount.val - burn) with
        | some nextScaled => ok (entry.1, { scaled_amount := nextScaled })
        | none => fail .integerOverflow
      else fail .assertionFailure
    else fail .assertionFailure

def applyDebtRepayments
    (debts : List (types.HubAssetKey × types.DebtPositionRaw))
    (repaid : List types.RepayEntry) :
    Result (List (types.HubAssetKey × types.DebtPositionRaw)) :=
  if repaid.all (fun r => decide (0 ≤ r.amount.val) &&
      debts.any (fun e => hubAssetKeyBEq e.1 r.hub_asset)) then
    resultMapM (applyDebtPos repaid) debts
  else fail .assertionFailure

def applyLiquidationToAccount (acc : types.Account) (repaid : List types.RepayEntry)
    (scaledSeized : List types.SeizeEntry) (socializeBadDebt : Bool) : Result types.Account := do
  let nextSupply ← applySupplySeizures acc.supply_positions scaledSeized
  let nextBorrow ← if socializeBadDebt then ok [] else applyDebtRepayments acc.borrow_positions repaid
  ok { owner := acc.owner, spoke_id := acc.spoke_id,
       supply_positions := nextSupply, borrow_positions := nextBorrow }

def SupplyPostRel (scaledSeized : List types.SeizeEntry)
    (e e' : types.HubAssetKey × types.AccountPositionRaw) : Prop :=
  e'.1 = e.1 ∧
  e'.2.scaled_amount.val = e.2.scaled_amount.val - seizedScaledForKey scaledSeized e.1 ∧
  0 ≤ e'.2.scaled_amount.val ∧
  e'.2.scaled_amount.val ≤ e.2.scaled_amount.val ∧
  e'.2.liquidation_threshold = e.2.liquidation_threshold ∧
  e'.2.liquidation_bonus = e.2.liquidation_bonus ∧
  e'.2.loan_to_value = e.2.loan_to_value ∧
  e'.2.liquidation_fees = e.2.liquidation_fees ∧
  (e.1 ∉ scaledSeized.map (fun s => s.hub_asset) → e'.2 = e.2)

def DebtPostRel (repaid : List types.RepayEntry)
    (e e' : types.HubAssetKey × types.DebtPositionRaw) : Prop :=
  e'.1 = e.1 ∧
  0 ≤ e'.2.scaled_amount.val ∧
  e'.2.scaled_amount.val ≤ e.2.scaled_amount.val ∧
  (e.1 ∉ repaid.map (fun r => r.hub_asset) → e'.2 = e.2) ∧
  (∀ r rest, repaid.filter (fun x => hubAssetKeyBEq x.hub_asset e.1) = r :: rest →
    e'.2.scaled_amount.val = e.2.scaled_amount.val -
      computeDebtBurn e.2.scaled_amount.val r.market_index.borrow_index.val
        r.feed.asset_decimals.val (repaidAmountForKey repaid e.1))

private theorem applySupplyPos_spec (scaledSeized : List types.SeizeEntry)
    (e e' : types.HubAssetKey × types.AccountPositionRaw)
    (h : applySupplyPos scaledSeized e = ok e') :
    SupplyPostRel scaledSeized e e' := by
  unfold applySupplyPos at h; dsimp only at h
  generalize hDelta : seizedScaledForKey scaledSeized e.1 = delta at h
  split at h
  · rename_i hBoundsDec
    have hBounds : 0 ≤ delta ∧ delta ≤ e.2.scaled_amount.val := by simpa using hBoundsDec
    split at h
    · rename_i hZero
      simp only [ok.injEq] at h; subst h
      exact ⟨rfl, by dsimp only; rw [hDelta, hZero]; omega, by dsimp only; omega, le_refl _,
        rfl, rfl, rfl, rfl, fun _ => rfl⟩
    · rename_i hZero
      have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (e.2.scaled_amount.val - delta)
      cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (e.2.scaled_amount.val - delta) with
      | none => simp [hOpt, Result.fail_eq_vis] at h
      | some nextScaled =>
        simp only [hOpt, ok.injEq] at h; rw [hOpt] at hMk; subst h
        exact ⟨rfl, by rw [hDelta]; exact hMk.1, by rw [hMk.1]; omega, by rw [hMk.1]; omega,
          rfl, rfl, rfl, rfl, fun hNotMem =>
            absurd (hDelta ▸ seizedScaledForKey_eq_zero_of_not_mem scaledSeized e.1 hNotMem) hZero⟩
  · simp [Result.fail_eq_vis] at h

private theorem applyDebtPos_spec (repaid : List types.RepayEntry)
    (e e' : types.HubAssetKey × types.DebtPositionRaw)
    (h : applyDebtPos repaid e = ok e') :
    DebtPostRel repaid e e' := by
  unfold applyDebtPos at h
  cases hFilt : repaid.filter (fun r => hubAssetKeyBEq r.hub_asset e.1) with
  | nil =>
    simp only [hFilt] at h
    by_cases hNonneg : 0 ≤ e.2.scaled_amount.val
    · simp only [hNonneg, decide_true, ↓reduceIte, ok.injEq] at h; subst h
      exact ⟨rfl, hNonneg, le_refl _, fun _ => rfl, fun _ _ hEq => by rw [hFilt] at hEq; cases hEq⟩
    · simp [hNonneg, Result.fail_eq_vis] at h
  | cons r rest =>
    simp only [hFilt] at h
    set repayAmt := ((r :: rest).map (·.amount.val)).sum
    set ib := r.market_index.borrow_index.val
    set dec := r.feed.asset_decimals.val
    by_cases hDom : 0 ≤ e.2.scaled_amount.val ∧ 0 ≤ repayAmt ∧ 0 < ib ∧ dec ≤ 18
    · simp only [hDom, and_self, decide_true, ↓reduceIte] at h
      set burn := computeDebtBurn e.2.scaled_amount.val ib dec repayAmt
      by_cases hBurn : 0 ≤ burn ∧ burn ≤ e.2.scaled_amount.val
      · simp only [hBurn, and_self, decide_true, ↓reduceIte] at h
        have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (e.2.scaled_amount.val - burn)
        cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (e.2.scaled_amount.val - burn) with
        | none => simp [hOpt, Result.fail_eq_vis] at h
        | some nextScaled =>
          simp only [hOpt, ok.injEq] at h; rw [hOpt] at hMk; subst h
          refine ⟨rfl, by rw [hMk.1]; omega, by rw [hMk.1]; omega, fun hNotMem => False.elim ?_,
            fun r' rest' hEq => ?_⟩
          · obtain ⟨hrMem, hrKey⟩ := List.mem_filter.mp (hFilt ▸ List.mem_cons_self :
              r ∈ repaid.filter (fun x => hubAssetKeyBEq x.hub_asset e.1))
            exact hNotMem (List.mem_map.mpr ⟨r, hrMem, (hubAssetKeyBEq_eq_true_iff r.hub_asset e.1).mp hrKey⟩)
          · rw [hFilt, List.cons.injEq] at hEq; obtain ⟨rfl, rfl⟩ := hEq
            rw [show repaidAmountForKey repaid e.1 = repayAmt by unfold repaidAmountForKey; rw [hFilt], hMk.1]
      · simp [hBurn, Result.fail_eq_vis] at h
    · simp [hDom, Result.fail_eq_vis] at h

theorem applyLiquidationToAccount_invariants
    (acc nextAcc : types.Account)
    (repaid : List types.RepayEntry) (scaledSeized : List types.SeizeEntry)
    (socializeBadDebt : Bool)
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    nextAcc.owner = acc.owner ∧
    nextAcc.spoke_id = acc.spoke_id ∧
    List.Forall₂ (SupplyPostRel scaledSeized) acc.supply_positions nextAcc.supply_positions ∧
    (socializeBadDebt = true → nextAcc.borrow_positions = []) ∧
    (socializeBadDebt = false →
      List.Forall₂ (DebtPostRel repaid) acc.borrow_positions nextAcc.borrow_positions ∧
      ((acc.borrow_positions : List _) ≠ [] → (nextAcc.borrow_positions : List _) ≠ [])) := by
  unfold applyLiquidationToAccount at hApply
  obtain ⟨nextSupply, hSup, hApply⟩ := ControllerAeneas.Proofs.pl_bind_ok hApply
  obtain ⟨nextBorrow, hDebt, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hApply
  simp only [ok.injEq] at hRet; subst hRet
  have hSupRel : List.Forall₂ (SupplyPostRel scaledSeized) acc.supply_positions nextSupply := by
    unfold applySupplySeizures at hSup
    split at hSup
    · exact resultMapM_forall2 (applySupplyPos_spec scaledSeized) _ _ hSup
    · simp [Result.fail_eq_vis] at hSup
  refine ⟨rfl, rfl, hSupRel, fun hSoc => by simp only [hSoc, ↓reduceIte, ok.injEq] at hDebt; exact hDebt.symm,
    fun hNoSoc => ?_⟩
  simp only [hNoSoc, Bool.false_eq_true, ↓reduceIte] at hDebt
  have hDebtRel : List.Forall₂ (DebtPostRel repaid) acc.borrow_positions nextBorrow := by
    unfold applyDebtRepayments at hDebt
    split at hDebt
    · exact resultMapM_forall2 (applyDebtPos_spec repaid) _ _ hDebt
    · simp [Result.fail_eq_vis] at hDebt
  refine ⟨hDebtRel, fun hNe hNil => hNe (List.eq_nil_of_length_eq_zero ?_)⟩
  have hLen := hDebtRel.length_eq
  rwa [show nextBorrow = [] from hNil, List.length_nil] at hLen

theorem applyLiquidationToAccount_preserves_handlesFit
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    (hFit : AccountHandlesFit acc)
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    AccountHandlesFit nextAcc := by
  obtain ⟨hOwn, -, hSupRel, hSocT, hSocF⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  refine ⟨hOwn ▸ hFit.1, fun p hp => ?_, ?_⟩
  · obtain ⟨e, he, hRel⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hSupRel p hp
    exact hRel.1 ▸ hFit.2.1 e he
  · cases hSoc : socializeBadDebt with
    | true => rw [hSocT hSoc]; intro _ hp; simp at hp
    | false =>
      intro p hp
      obtain ⟨e, he, hRel⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right (hSocF hSoc).1 p hp
      exact hRel.1 ▸ hFit.2.2 e he

theorem applyLiquidationToAccount_preserves_nodup
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc) :
    (nextAcc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst =
      (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst ∧
    (socializeBadDebt = false →
      (nextAcc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst =
        (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst) := by
  obtain ⟨-, -, hSupRel, -, hSocF⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  have hMapEq : ∀ {V : Type} {R : (types.HubAssetKey × V) → (types.HubAssetKey × V) → Prop}
      {l₁ l₂ : List (types.HubAssetKey × V)},
      List.Forall₂ R l₁ l₂ → (∀ a b, R a b → b.1 = a.1) → l₂.map Prod.fst = l₁.map Prod.fst := by
    intro V R l₁ l₂ hf hK; induction hf with | nil => rfl | cons hab _ ih => simp [hK _ _ hab, ih]
  exact ⟨hMapEq hSupRel (fun _ _ h => h.1), fun hNoSoc => hMapEq (hSocF hNoSoc).1 (fun _ _ h => h.1)⟩

private theorem forall2_supplyPostRel_to_supplyAfter
    {scaledSeized : List types.SeizeEntry}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    {l₁ l₂ : List (types.HubAssetKey × types.AccountPositionRaw)}
    (hRel : List.Forall₂ (SupplyPostRel scaledSeized) l₁ l₂)
    (hMatch : ∀ e ∈ l₁, seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G) l₁ l₂ := by
  induction hRel with
  | nil => exact .nil
  | @cons a _ _ _ hab _ ih =>
    exact .cons ⟨hab.1, by rw [hab.2.1, hMatch a (by simp)], hab.2.2.2.2.1⟩
      (ih (fun e he => hMatch e (by simp [he])))

theorem applyLiquidationToAccount_supplyAfter_of_eq
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc)
    (hMatch : ∀ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G)
      acc.supply_positions nextAcc.supply_positions :=
  forall2_supplyPostRel_to_supplyAfter
    (applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply).2.2.1 hMatch

private theorem is_socializable_bad_debt_ok_iff (debt coll : math.fp.Wad) (b : Bool)
    (h : positions.liquidation.curve.is_socializable_bad_debt debt coll = ok b) :
    b = true ↔ (coll.val < debt.val ∧ coll.val ≤ 5 * 10^18) :=
  ControllerAeneas.Proofs.pl_spec_ok (ControllerAeneas.Proofs.is_socializable_bad_debt_spec debt coll) h

section LiquidationFlows

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

structure LiquidationCommitOutput where
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterTotals : context.Context

noncomputable def liquidateCommitCore
    (liquidator poolAddr : StellarAsset.Address) (e1 : EnvState)
    (accountId : Nat) (account : types.Account) (ctx1 : context.Context)
    (repaid : List types.RepayEntry) (seized : List types.SeizeEntry)
    (transferAmount : Int) (eventUsd : math.fp.Wad) :
    Result (LiquidationCommitOutput × EnvState) := do
  let midAccount ← applyLiquidationToAccount account repaid seized false
  let (postTotals, ctx2) ← risk.totals.calculate_account_risk_totals () ctx1
    midAccount.supply_positions midAccount.borrow_positions
  let socializeBadDebt ← positions.liquidation.curve.is_socializable_bad_debt
    postTotals.total_debt postTotals.total_collateral
  let nextAccount ← applyLiquidationToAccount account repaid seized socializeBadDebt
  let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr transferAmount
  let e3 ← HostBridge.storageSet e2 .persistent accountCodec accountId nextAccount
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8] (.int128 .signed eventUsd.bv)
  ok ({ midAccount, postTotals, socializeBadDebt, nextAccount, ctxAfterTotals := ctx2 }, e4)

private theorem liquidateCommitCore_spec
    {liquidator poolAddr : StellarAsset.Address} {e1 next : EnvState}
    {accountId : Nat} {account : types.Account} {ctx1 : context.Context}
    {repaid : List types.RepayEntry} {seized : List types.SeizeEntry}
    {transferAmount : Int} {eventUsd : math.fp.Wad} {core : LiquidationCommitOutput}
    (hHandles : AccountHandlesFit account)
    (hCore : liquidateCommitCore liquidator poolAddr e1 accountId account ctx1
      repaid seized transferAmount eventUsd = ok (core, next)) :
    next.ctx = e1.ctx ∧
    applyLiquidationToAccount account repaid seized false = ok core.midAccount ∧
    ∃ e2,
      HostBridge.sacTransfer e1 liquidator poolAddr transferAmount = ok e2 ∧
      (HostBridge.storageGet next .persistent accountCodec accountId = ok (some core.nextAccount) ∧
        core.nextAccount.owner = account.owner ∧
        core.nextAccount.spoke_id = account.spoke_id ∧
        List.Forall₂ (SupplyPostRel seized) account.supply_positions core.nextAccount.supply_positions ∧
        (core.socializeBadDebt = true ↔
          core.postTotals.total_collateral.val < core.postTotals.total_debt.val ∧
          core.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
        (core.socializeBadDebt = true → core.nextAccount.borrow_positions = []) ∧
        (core.socializeBadDebt = false →
          List.Forall₂ (DebtPostRel repaid) account.borrow_positions core.nextAccount.borrow_positions)) ∧
      (∀ owner : Auth.ContractId,
        next.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
          e2.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner))) ∧
      (∀ slot, slot.durability ≠ .temporary →
        (∀ owner, slot ≠ e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
        slot ≠ e1.ctx.storage.slot .persistent (accountCodec.encodeKey accountId) →
        next.state.store slot = e1.state.store slot) ∧
      ∃ prior, next.state.events.toList = prior ++
        [⟨e1.ctx.contractId, [.symbol "liquidate".toUTF8], .int128 .signed eventUsd.bv, false, true⟩] := by
  unfold liquidateCommitCore at hCore
  obtain ⟨midAcc, hMid, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨⟨postT, ctx2⟩, _, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨soc, hSoc, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨nextAcc, hNext, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e2, h2, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e3, h3, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hOwn, hSpoke, hSupRel, hDebtSocT, hDebtSocF⟩ :=
    applyLiquidationToAccount_invariants account nextAcc repaid seized soc hNext
  have hGet4 : HostBridge.storageGet e4 .persistent accountCodec accountId = ok (some nextAcc) := by
    rw [HostBridge.storageGet_after_emitEvent h4, HostBridge.storageGet_after_set h3
      (accountCodec_roundtrip_of_handlesFit (applyLiquidationToAccount_preserves_handlesFit hHandles hNext))]
  have hCtx2 := HostBridge.sacTransfer_preserves_ctx h2
  have hCtx3 := HostBridge.storageSet_preserves_ctx h3
  obtain ⟨hEvCtx, hEvStore⟩ := HostBridge.emitEvent_preserves_ctx_and_store h4
  obtain ⟨_, hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol "liquidate".toUTF8] (.int128 .signed eventUsd.bv)
  rw [hEv] at h4; simp only [ok.injEq] at h4; subst h4
  refine ⟨by rw [hEvCtx, hCtx3, hCtx2], hMid, e2, h2,
    ⟨hGet4, hOwn, hSpoke, hSupRel, is_socializable_bad_debt_ok_iff postT.total_debt postT.total_collateral soc hSoc,
      hDebtSocT, fun hF => (hDebtSocF hF).1⟩,
    fun owner => by
      rw [hEvStore, HostBridge.storageSet_preserves_other_slots h3 _
        (by rw [hCtx2]; exact (accountCodec_slot_ne_sac_slot e1.ctx.storage accountId owner).symm)],
    fun slot hNonTemp hNonSac hNonAcc => by
      rw [hEvStore, HostBridge.storageSet_preserves_other_slots h3 slot (by rw [hCtx2]; exact hNonAcc),
        HostBridge.sacTransfer_preserves_persistent_other_slots h2 slot hNonTemp hNonSac],
    ⟨e3.state.events.toList, by rw [hList, hCtx3, hCtx2]⟩⟩

structure LiquidationPlanRequest where
  accountId : Nat
  account : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayAsset : aeneas_soroban_shim.Address

structure LiquidationPlanOutput where
  plan : positions.liquidation.math.LiquidationPlan
  transferAmount : Int
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterPlan : context.Context
  ctxAfterTotals : context.Context

noncomputable def liquidatePlanFlow (liquidator poolAddr : StellarAsset.Address) (env : EnvState)
    (req : LiquidationPlanRequest) :
    Result (LiquidationPlanOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
  let commit ← liquidateCommitCore liquidator poolAddr e1 req.accountId req.account ctx1
    plan.repayment.repaid plan.seized transferAmount plan.repayment.repay_usd
  ok ({ plan, transferAmount, midAccount := commit.1.midAccount, postTotals := commit.1.postTotals,
        socializeBadDebt := commit.1.socializeBadDebt, nextAccount := commit.1.nextAccount,
        ctxAfterPlan := ctx1, ctxAfterTotals := commit.1.ctxAfterTotals }, commit.2)

theorem liquidatePlanFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationPlanRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidatePlanFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidatePlanFlow, HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem liquidatePlanFlow_unsettled_asset_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationPlanRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hUnsettled : ∃ e ∈ (plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset ≠ req.repayAsset) :
    HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req =
      (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidatePlanFlow, hAuth, hPlan,
    deriveRepayTransferAmount_unsettled_asset_fail plan.repayment.repaid req.repayAsset hUnsettled,
    Result.fail_eq_vis]
  congr 1; funext x; exact PEmpty.elim x

theorem liquidatePlanFlow_seized_le_held_and_isolated
    (liquidator poolAddr : StellarAsset.Address) (env next : EnvState)
    (req : LiquidationPlanRequest) (out : LiquidationPlanOutput)
    (hkeys : ((req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup)
    (hHandles : AccountHandlesFit req.account)
    (hFlow : liquidatePlanFlow liquidator poolAddr env req = ok (out, next)) :
    (∀ x ∈ (out.plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    ((out.plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup ∧
    (out.transferAmount =
        (out.plan.repayment.repaid : List types.RepayEntry).foldl
          (fun acc e => acc + e.amount.val) 0 ∧
      out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
      out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
      0 < out.transferAmount ∧
      (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
      ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
        e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
    (HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
      out.nextAccount.owner = req.account.owner ∧
      out.nextAccount.spoke_id = req.account.spoke_id ∧
      List.Forall₂ (SupplyPostRel out.plan.seized)
        req.account.supply_positions out.nextAccount.supply_positions ∧
      (out.socializeBadDebt = true ↔
        out.postTotals.total_collateral.val < out.postTotals.total_debt.val ∧
        out.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
      (out.socializeBadDebt = true → out.nextAccount.borrow_positions = []) ∧
      (out.socializeBadDebt = false →
        List.Forall₂ (DebtPostRel out.plan.repayment.repaid)
          req.account.borrow_positions out.nextAccount.borrow_positions)) ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      next.state.store slot = env.state.store slot) ∧
    ∃ prior, next.state.events.toList = prior ++
      [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
        .int128 .signed out.plan.repayment.repay_usd.bv, false, true⟩] := by
  unfold liquidatePlanFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨core, e4⟩, hCore, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments req.ctx ctx1 plan' hkeys hPlan
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨_, _, _, _, hAccPost, _, hIsol, hEv⟩ := liquidateCommitCore_spec hHandles hCore
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  refine ⟨hSeized, hNodup,
    ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, fun e he => ⟨hAllAsset e he, hAllPos e he⟩, hAmtWit⟩,
    hAccPost, fun slot hNonTemp hNonSac hNonAcc => ?_, by simpa [hCtx1] using hEv⟩
  rw [hIsol slot hNonTemp (by simpa [hCtx1] using hNonSac) (by simpa [hCtx1] using hNonAcc)]
  exact HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNonTemp

structure LiquidationExecutionRequest where
  accountId : Nat
  account : types.Account
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayAsset : aeneas_soroban_shim.Address
  receivedUsd : math.fp.Wad

structure LiquidationExecutionOutput where
  plan : positions.liquidation.math.LiquidationPlan
  scaledSeized : aeneas_soroban_shim.Vec types.SeizeEntry
  transferAmount : Int
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterPlan : context.Context
  ctxAfterTotals : context.Context

noncomputable def liquidateExecutionFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest) :
    Result (LiquidationExecutionOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
  let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
  let scaledSeized ← positions.liquidation.math.scale_seizures_to_received ()
    plan.seized req.receivedUsd plan.repayment.repay_usd
  let commit ← liquidateCommitCore liquidator poolAddr e1 req.accountId req.account ctx1
    plan.repayment.repaid scaledSeized transferAmount req.receivedUsd
  ok ({ plan, scaledSeized, transferAmount, midAccount := commit.1.midAccount,
        postTotals := commit.1.postTotals, socializeBadDebt := commit.1.socializeBadDebt,
        nextAccount := commit.1.nextAccount, ctxAfterPlan := ctx1,
        ctxAfterTotals := commit.1.ctxAfterTotals }, commit.2)

theorem liquidateExecutionFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationExecutionRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidateExecutionFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidateExecutionFlow, HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

theorem liquidateExecutionFlow_plan_fail_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (err : Error)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hFail : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      .fail err) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req = (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold liquidateExecutionFlow; rw [hAuth, bind_ok, hFail]
  simp only [Result.fail_eq_vis, Std.bind_vis]; congr 1; funext x; exact PEmpty.elim x

theorem liquidateExecutionFlow_repay_asset_fail_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context) (err : Error)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hFail : deriveRepayTransferAmount plan.repayment.repaid req.repayAsset = .fail err) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req = (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidateExecutionFlow, hAuth, hPlan, hFail, Result.fail_eq_vis]
  congr 1; funext x; exact PEmpty.elim x

theorem liquidateExecutionFlow_unsettled_asset_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (plan : positions.liquidation.math.LiquidationPlan)
    (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hPlan : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      ok (plan, ctx1))
    (hUnsettled : ∃ e ∈ (plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset ≠ req.repayAsset) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req =
      (.fail .assertionFailure, env) :=
  liquidateExecutionFlow_repay_asset_fail_rolls_back liquidator poolAddr env e1 req plan ctx1
    .assertionFailure hAuth hPlan
    (deriveRepayTransferAmount_unsettled_asset_fail plan.repayment.repaid req.repayAsset hUnsettled)

theorem scaled_seizures_le_held
    (acc : types.Account) (seized scaled : List types.SeizeEntry) (num den : Int)
    (hNum : 0 ≤ num) (hLt : num < den)
    (hSeized : ∀ x ∈ seized, ∃ pos : types.AccountPositionRaw,
      ControllerAeneas.Proofs.mapLookup acc.supply_positions x.hub_asset = some pos ∧
      0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val)
    (hNodup : (seized.map (fun x => x.hub_asset)).Nodup)
    (hScaled : List.Forall₂ (ControllerAeneas.Proofs.ScaledEntry num den) seized scaled) :
    (∀ y ∈ scaled, ∃ pos : types.AccountPositionRaw,
      ControllerAeneas.Proofs.mapLookup acc.supply_positions y.hub_asset = some pos ∧
      0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    (scaled.map (fun y => y.hub_asset)).Nodup := by
  have hKeysEq : scaled.map (·.hub_asset) = seized.map (·.hub_asset) := by
    clear hSeized hNodup; induction hScaled with | nil => rfl | cons hab _ ih => simp [hab.1, ih]
  refine ⟨fun y hy => ?_, hKeysEq ▸ hNodup⟩
  obtain ⟨x, hx, hxy⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hScaled y hy
  obtain ⟨pos, hMap, hPos0, hPosLe⟩ := hSeized x hx
  have hBounds := ControllerAeneas.Proofs.floor_ratio_le x.scaled_amount.val num den
    hPos0.le hNum hLt.le (by omega) hxy.2.2.2.2.1
  exact ⟨pos, hxy.1 ▸ hMap, hBounds.1, le_trans hBounds.2 hPosLe⟩

def LiquidationHostPost
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue) : Prop :=
  (out.transferAmount =
      (out.plan.repayment.repaid : List types.RepayEntry).foldl (fun acc e => acc + e.amount.val) 0 ∧
    out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
    out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
    0 < out.transferAmount ∧ out.transferAmount ≤ lBefore.amount ∧
    (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
    ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
  (∃ lAfter pAfter : SacContractBalance.BalanceValue,
    SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
    SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
    lAfter.amount = lBefore.amount - out.transferAmount ∧
    pAfter.amount = pBefore.amount + out.transferAmount ∧
    lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
  (HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
    out.nextAccount.owner = req.account.owner ∧
    out.nextAccount.spoke_id = req.account.spoke_id ∧
    List.Forall₂ (SupplyPostRel out.scaledSeized)
      req.account.supply_positions out.nextAccount.supply_positions ∧
    (out.socializeBadDebt = true ↔
      out.postTotals.total_collateral.val < out.postTotals.total_debt.val ∧
      out.postTotals.total_collateral.val ≤ 5 * 10^18) ∧
    (out.socializeBadDebt = true → out.nextAccount.borrow_positions = []) ∧
    (out.socializeBadDebt = false →
      List.Forall₂ (DebtPostRel out.plan.repayment.repaid)
        req.account.borrow_positions out.nextAccount.borrow_positions)) ∧
  (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
    next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
      env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) ∧
  (∀ slot, slot.durability ≠ .temporary →
    (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
    slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
    next.state.store slot = env.state.store slot) ∧
  ∃ prior, next.state.events.toList = prior ++
    [⟨env.ctx.contractId, [.symbol "liquidate".toUTF8],
      .int128 .signed req.receivedUsd.bv, false, true⟩]

private theorem sacTransfer_contract_some_balances {env next : EnvState}
    {lId pId : Auth.ContractId} {amt : Int}
    {lBefore pBefore : SacContractBalance.BalanceValue}
    (hNe : lId ≠ pId)
    (hT : HostBridge.sacTransfer env (.contract lId) (.contract pId) amt = ok next)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore)) :
    0 ≤ amt ∧ amt ≤ lBefore.amount ∧
    (∃ lAfter pAfter : SacContractBalance.BalanceValue,
      SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
      SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
      lAfter.amount = lBefore.amount - amt ∧ pAfter.amount = pBefore.amount + amt ∧
      lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
    (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
      next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) := by
  obtain ⟨hAmt0, lOpt', pOpt', hRL', hRP', hDiff, -, hCons⟩ :=
    SacConservation.sacTransfer_contract_conserves_sum hT hReadL hReadP
  have hAmtLe : amt ≤ lBefore.amount := by
    simpa [SacConservation.sacBalanceVal] using SacConservation.sacTransfer_contract_amt_le hT hReadL
  obtain ⟨st, hTr, rfl⟩ := HostBridge.sacTransfer_elim hT
  obtain ⟨_, _, live, spent, received, _, hAuth, hExt, hSpend, hRec, _, rfl⟩ :=
    StellarAsset.transfer_ok_elim hTr
  obtain ⟨spentStore, hSpSt, hSpEq⟩ := SacContractBalance.map_eq_ok hSpend
  obtain ⟨recStore, hRcSt, hRcEq⟩ := SacContractBalance.map_eq_ok hRec
  have hSpStore : spent.store = spentStore := by rw [← hSpEq]
  have hRcStore : received.store = recStore := by rw [← hRcEq]
  rw [hSpStore] at hRcSt
  have hLiveSlot : ∀ owner,
      live.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner => by
    rw [congrFun (StellarAsset.extend_preserves_fields hExt).1]
    exact (LedgerState.authorizeAddressOpt_default_preserves hAuth).2 _ fun k heq => by
      have := congrArg Storage.Slot.durability heq
      simp [Storage.Context.slot, LedgerState.nonceSlot_durability] at this
  have hLiveL : SacContractBalance.read env.ctx.storage live.store lId = .ok (some lBefore) := by
    rw [SacContractBalance.read_congr_slot (hLiveSlot lId)]; exact hReadL
  obtain ⟨-, -, hFitsL, hValL, hSpOther⟩ :=
    SacContractBalance.spend_existing_effect _ _ _ _ _ _ _ _ hLiveL hSpSt
  obtain ⟨_, pAfter, _, hRecP, _, _, hRcOther⟩ := SacContractBalance.receive_bal_effect hRcSt
  have hRecL : SacContractBalance.read env.ctx.storage recStore lId =
      .ok (some { lBefore with amount := lBefore.amount - amt }) :=
    SacContractBalance.read_of_valueAt_encode hLiveL
      (by simpa [Storage.valueAt, hRcOther _ (SacConservation.sacSlot_ne_of_ne hNe env.ctx.storage)] using hValL) hFitsL
  rw [← hRcStore] at hRecL hRecP
  dsimp only at hRL' hRP'
  cases hRL'.symm.trans hRecL; cases hRP'.symm.trans hRecP
  obtain ⟨hLA, hPA⟩ := hDiff hNe
  refine ⟨hAmt0, hAmtLe, ⟨_, _, hRecL, hRecP, hLA, hPA, hCons⟩, fun other hNeL hNeP => ?_⟩
  change received.store _ = env.state.store _
  rw [hRcStore, hRcOther _ (SacConservation.sacSlot_ne_of_ne hNeP _),
    hSpOther _ (SacConservation.sacSlot_ne_of_ne hNeL _), hLiveSlot other]

theorem liquidateExecutionFlow_sac_conserves_balance_and_isolated
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hHandles : AccountHandlesFit req.account)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore))
    (hFlow : liquidateExecutionFlow (.contract lId) (.contract pId) env req = ok (out, next)) :
    LiquidationHostPost lId pId env next req out lBefore pBefore := by
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨core, e4⟩, hCore, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet; obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨hNextCtx, _, e2, h2, hAccPost, hPresSac, hIsol, hEv⟩ := liquidateCommitCore_spec hHandles hCore
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  have hAuthNT : ∀ owner, e1.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
      env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner =>
    HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp [Storage.Context.slot])
  have hReadL1 : SacContractBalance.read e1.ctx.storage e1.state.store lId = .ok (some lBefore) := by
    rw [hCtx1, SacContractBalance.read_congr_slot (hAuthNT lId)]; exact hReadL
  have hReadP1 : SacContractBalance.read e1.ctx.storage e1.state.store pId = .ok (some pBefore) := by
    rw [hCtx1, SacContractBalance.read_congr_slot (hAuthNT pId)]; exact hReadP
  obtain ⟨-, hAmtLe, ⟨lAfter, pAfter, hReadL2, hReadP2, hLAmt, hPAmt, hCons⟩, hThird2⟩ :=
    sacTransfer_contract_some_balances hNe h2 hReadL1 hReadP1
  have hCtx2 := HostBridge.sacTransfer_preserves_ctx h2
  refine ⟨⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAmtLe,
      fun e he => ⟨hAllAsset e he, hAllPos e he⟩, hAmtWit⟩,
    ⟨lAfter, pAfter, ?_, ?_, hLAmt, hPAmt, hCons⟩, hAccPost, ?_, ?_, by simpa [hCtx1] using hEv⟩
  · rw [hNextCtx, hCtx1, SacContractBalance.read_congr_slot (by simpa [hCtx1] using hPresSac lId)]
    simpa [hCtx2, hCtx1] using hReadL2
  · rw [hNextCtx, hCtx1, SacContractBalance.read_congr_slot (by simpa [hCtx1] using hPresSac pId)]
    simpa [hCtx2, hCtx1] using hReadP2
  · intro other hNeL hNeP
    rw [show e4.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        e2.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) by
      simpa [hCtx1] using hPresSac other]
    exact (show e2.state.store _ = e1.state.store _ by simpa [hCtx1] using hThird2 other hNeL hNeP).trans (hAuthNT other)
  · intro slot hNonTemp hNonSac hNonAcc
    rw [hIsol slot hNonTemp (by simpa [hCtx1] using hNonSac) (by simpa [hCtx1] using hNonAcc)]
    exact HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNonTemp

theorem full_liquidation_invariant_chain
    -- Host & flow parameters
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue)
    (hNe : lId ≠ pId)
    (hHandles : AccountHandlesFit req.account)
    (hReadL : SacContractBalance.read env.ctx.storage env.state.store lId = .ok (some lBefore))
    (hReadP : SacContractBalance.read env.ctx.storage env.state.store pId = .ok (some pBefore))
    (hFlow : liquidateExecutionFlow (.contract lId) (.contract pId) env req = ok (out, next))
    -- Distinct map keys on the liquidated account (Soroban `Map` invariant)
    (hSupKeys : ((req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup)
    (hDebtKeys : ((req.account.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map
      Prod.fst).Nodup)
    -- Repayment normalization & HF-preservation parameters
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve)
    (P : List (types.HubAssetKey × Std.I128))
    (hagg : payment_legs.aggregate_positive_payments () req.payments = ok P)
    (hok : ∀ l ∈ P, ControllerAeneas.Proofs.RepayLegOK req.ctx req.account l)
    (htrim : ∀ l ∈ P, ControllerAeneas.Proofs.RepayLegTrimOK req.ctx req.account l)
    (hlen : P.length < 2^32)
    (hfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legUsd req.ctx req.account) P +
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legUnitP req.ctx) P < 2^127)
    (hd : ControllerAeneas.Proofs.EstDomain snap bb curve)
    (hwu : ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment () req.account snap q b req.ctx = ok r ∧
        0 ≤ r.1.val)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg () req.account l c = ok r)
    (normRes : positions.liquidation.math.NormalizedRepaymentPlan × context.Context)
    (hnorm : positions.liquidation.math.normalize_repayment_plan () req.account req.payments
      snap bb curve req.ctx = ok normRes)
    -- Underdelivery receipt matching `apply_liquidation_repayments`
    (liqAddr : aeneas_soroban_shim.Address)
    (hApplyOk : ∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      ControllerAeneas.Proofs.ApplyLegOK req.account liqAddr e)
    (hRcv : req.receivedUsd.val =
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.legRecv liqAddr)
        out.plan.repayment.repaid)
    (hSzOk : req.receivedUsd.val < out.plan.repayment.repay_usd.val →
      ∀ e ∈ (out.plan.seized : List types.SeizeEntry), ControllerAeneas.Proofs.SeizeEntryOk e)
    -- Pre/post totals domain & HF-preserving cap for `health_after_executed_plan` on `out.midAccount`
    (hs : ∀ e ∈ req.account.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb : ∀ e ∈ req.account.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      req.account.supply_positions < 2^127)
    (hbfit : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.account.borrow_positions < 2^127)
    (hs' : ∀ e ∈ out.midAccount.supply_positions, ControllerAeneas.Proofs.RawSupplyOK req.ctx e)
    (hb' : ∀ e ∈ out.midAccount.borrow_positions, ControllerAeneas.Proofs.RawDebtOK req.ctx e)
    (hsfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rCeil req.ctx)
      out.midAccount.supply_positions < 2^127)
    (hbfit' : ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      out.midAccount.borrow_positions < 2^127)
    (hb0 : 0 ≤ normRes.1.bonus.val) (hbB : normRes.1.bonus.val ≤ 10^8)
    (hsa : normRes.1.seize_all = false)
    (hlegs : ∀ e ∈ req.account.supply_positions,
      ControllerAeneas.Proofs.SzLegOK
        (ControllerAeneas.Proofs.planLeg req.ctx
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) normRes.1 e))
    (hSzMatch : ∀ e ∈ (req.account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      seizedScaledForKey out.scaledSeized e.1 =
        ControllerAeneas.Proofs.haSigma
          (ControllerAeneas.Proofs.planLeg req.ctx
            (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
              req.account.supply_positions) normRes.1) e)
    (hdebt : List.Forall₂
      (ControllerAeneas.Proofs.DebtAfter req.ctx
        (ControllerAeneas.Proofs.planA normRes.1) (ControllerAeneas.Proofs.planU normRes.1))
      req.account.borrow_positions out.midAccount.borrow_positions)
    (hdl : ∀ e ∈ req.account.borrow_positions,
      0 < ControllerAeneas.Proofs.borrowIndexOf req.ctx e.1 ∧
      ControllerAeneas.Proofs.borrowIndexOf req.ctx e.1 ≤ 10^36 ∧
      ControllerAeneas.Proofs.decOf req.ctx e.1.asset ≤ 18)
    (hD : 0 < ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
      req.account.borrow_positions)
    (hC : 0 < ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
      req.account.supply_positions)
    (hcap : (10^4 + normRes.1.bonus.val) *
        ControllerAeneas.Proofs.huD
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rLt req.ctx)
            req.account.supply_positions * 10^18)
          (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
            req.account.supply_positions) ≤
      ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rLt req.ctx)
        req.account.supply_positions * 10^18 /
        ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rDebt .Ceil req.ctx)
          req.account.borrow_positions * 10^4)
    -- Account handle for post-liquidation bad-debt check
    (accIdU64 : Std.U64) :
    -- (1) Repayment conservation & validation
    (ControllerAeneas.Proofs.amtSum normRes.1.repaid +
        ControllerAeneas.Proofs.refSum normRes.1.refunds =
        ControllerAeneas.Proofs.lsum (fun l => l.2.val) P ∧
      positions.liquidation.math.NormalizedRepaymentPlan.validate normRes.1 () = ok () ∧
      0 ≤ normRes.1.repay_usd.val ∧
      normRes.1.repay_usd.val = ControllerAeneas.Proofs.usdSum normRes.1.repaid) ∧
    -- (2) Per-position seizure cap (INV-LIQ-02), Nodup & LiquidationPlan::validate
    ((∀ x ∈ (out.plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((out.plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup ∧
      positions.liquidation.math.LiquidationPlan.validate out.plan () = ok () ∧
      ∀ e ∈ (out.plan.seized : List types.SeizeEntry),
        ControllerAeneas.Proofs.SeizeEntryValid e) ∧
    -- (3) Underdelivery proportional scaling (INV-LIQ-03) & scaled seizure cap
    (req.receivedUsd.val ≤ out.plan.repayment.repay_usd.val ∧
      (out.plan.repayment.repay_usd.val ≤ req.receivedUsd.val →
        out.scaledSeized = out.plan.seized) ∧
      (req.receivedUsd.val < out.plan.repayment.repay_usd.val →
        List.Forall₂
          (ControllerAeneas.Proofs.ScaledEntry req.receivedUsd.val
            out.plan.repayment.repay_usd.val)
          out.plan.seized out.scaledSeized) ∧
      (∀ y ∈ (out.scaledSeized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions y.hub_asset = some pos ∧
        0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((out.scaledSeized : List types.SeizeEntry).map (fun y => y.hub_asset)).Nodup) ∧
    -- (4) Post-liquidation health-factor preservation + (5) Bad-debt threshold (INV-LIQ-04)
    (∃ pre post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals () req.ctx
        req.account.supply_positions req.account.borrow_positions = ok (pre, req.ctx) ∧
      risk.totals.calculate_account_risk_totals () req.ctx
        out.midAccount.supply_positions out.midAccount.borrow_positions = ok (post, req.ctx) ∧
      (pre.weighted_collateral.val : ℚ) * post.total_debt.val -
          pre.weighted_collateral.val *
            (ControllerAeneas.Proofs.lsum
              (fun e => 3 * 10^54 + 6 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset)
              req.account.borrow_positions : ℚ) / (2 * 10^54) -
          pre.total_debt.val * ControllerAeneas.Proofs.haErrC normRes.1.repay_usd.val
            (ControllerAeneas.Proofs.szOpb normRes.1.bonus.val)
            (ControllerAeneas.Proofs.szBudget normRes.1.repay_usd.val normRes.1.bonus.val)
            pre.total_collateral.val
            req.account.supply_positions.length
            (ControllerAeneas.Proofs.lsum ControllerAeneas.Proofs.haLT req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (10^54 + 2 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset))
              req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (ControllerAeneas.Proofs.planLeg req.ctx
                  (ControllerAeneas.Proofs.lsum (ControllerAeneas.Proofs.rHU req.ctx)
                    req.account.supply_positions) normRes.1 e).Slack)
              req.account.supply_positions)
            (ControllerAeneas.Proofs.lsum
              (fun e => ControllerAeneas.Proofs.haLT e *
                (2 * 10^54 + 4 * 10^36 * ControllerAeneas.Proofs.priceOf req.ctx e.1.asset))
              req.account.supply_positions)
        ≤ (post.weighted_collateral.val : ℚ) * pre.total_debt.val ∧
      positions.liquidation.apply.check_bad_debt_after_liquidation () req.ctx accIdU64
        out.midAccount post =
        if (out.midAccount.borrow_positions : List _) = [] then
          (do account_store.cleanup_account_if_empty () out.midAccount accIdU64; ok req.ctx)
        else if post.total_collateral.val < post.total_debt.val ∧
            post.total_collateral.val ≤ 5 * 10^18 then
          positions.liquidation.bad_debt.execute_bad_debt_cleanup () req.ctx accIdU64
            out.midAccount post
        else ok req.ctx) ∧
    -- (6) Host SAC balance conservation, complete single-asset repayment settlement,
    --     persisted account read-back, third-party & persistent storage isolation, and
    --     `"liquidate"` event integrity
    LiquidationHostPost lId pId env next req out lBefore pBefore := by
  -- Extract intermediate steps of `liquidateExecutionFlow`
  have hHost := liquidateExecutionFlow_sac_conserves_balance_and_isolated lId pId env next req out
    lBefore pBefore hNe hHandles hReadL hReadP hFlow
  unfold liquidateExecutionFlow at hFlow
  obtain ⟨e1, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨tAmt, -, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨scaled', hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨⟨core, e4⟩, hCore, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨-, hMid, -⟩ := liquidateCommitCore_spec hHandles hCore
  have hRepSpec := ControllerAeneas.Proofs.pl_spec_ok
    (ControllerAeneas.Proofs.repayment_plan_spec () req.account req.payments snap bb curve req.ctx
      P hagg hok htrim hlen hfit hd hwu hrep) hnorm
  obtain ⟨hNormVal, hNorm0, hNormSum⟩ :=
    ControllerAeneas.Proofs.normalized_repayment_plan_validate_of_normalize () req.account
      req.payments snap bb curve req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments req.ctx ctx1 plan' hSupKeys hPlan
  obtain ⟨hPlanVal, hPlanSum, hSeizeValid⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_valid () req.account req.payments req.ctx ctx1 plan' hPlan
  obtain ⟨hRcvLe, hUnderSpec⟩ :=
    ControllerAeneas.Proofs.underdelivery_scales_seizures () liqAddr req.account
      plan'.repayment.repaid plan'.seized hApplyOk req.receivedUsd plan'.repayment.repay_usd hRcv hPlanSum hSzOk
  obtain ⟨hFullScale, hShortScale⟩ := ControllerAeneas.Proofs.pl_spec_ok hUnderSpec hScale
  have hScaledBounded :
      (∀ y ∈ (scaled' : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions y.hub_asset = some pos ∧
        0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((scaled' : List types.SeizeEntry).map (·.hub_asset)).Nodup := by
    by_cases hlt : req.receivedUsd.val < plan'.repayment.repay_usd.val
    · exact scaled_seizures_le_held req.account plan'.seized scaled' req.receivedUsd.val plan'.repayment.repay_usd.val
        (hRcv ▸ (ControllerAeneas.Proofs.legRecv_le_planned liqAddr req.account plan'.repayment.repaid hApplyOk).1)
        hlt hSeized hNodup (hShortScale hlt)
    · rw [hFullScale (by omega)]
      exact ⟨fun y hy => let ⟨pos, hm, h0, hle⟩ := hSeized y hy; ⟨pos, hm, h0.le, hle⟩, hNodup⟩
  obtain ⟨pre, post, hPre, hPost, hHf⟩ :=
    ControllerAeneas.Proofs.health_after_executed_plan () req.account req.payments snap bb curve
      req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
      core.midAccount.supply_positions core.midAccount.borrow_positions
      hDebtKeys hs hb hsfit hbfit hs' hb' hsfit' hbfit' hb0 hbB hsa hlegs
      (applyLiquidationToAccount_supplyAfter_of_eq hMid hSzMatch) hdebt hdl hD hC hcap
  exact ⟨⟨hRepSpec.2.1, hNormVal, hNorm0, hNormSum⟩,
    ⟨hSeized, hNodup, hPlanVal, hSeizeValid⟩,
    ⟨hRcvLe, hFullScale, hShortScale, hScaledBounded.1, hScaledBounded.2⟩,
    ⟨pre, post, hPre, hPost, hHf,
      ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq () req.ctx accIdU64 core.midAccount post⟩,
    hHost⟩

end LiquidationFlows

section NonVacuity

set_option maxRecDepth 20000

theorem liquidation_seized_nonvacuous :
    ((ControllerAeneas.Proofs.exAcc.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup ∧
    ∃ r, positions.liquidation.math.calculate_seized_collateral ()
        ControllerAeneas.Proofs.exAcc ControllerAeneas.Proofs.exTc
        ControllerAeneas.Proofs.exRep ControllerAeneas.Proofs.exCtx = ok r ∧
      ∃ x, r.1.1 = [x] ∧ x.hub_asset = ControllerAeneas.Proofs.exKey ∧
        x.scaled_amount.val = 105 * 10^27 ∧
        ControllerAeneas.Proofs.heldRaw (ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos) = 10^30 :=
  ControllerAeneas.Proofs.seized_le_held_nonvacuous

theorem underdelivery_and_bad_debt_nonvacuous :
    (∃ scaled e',
      positions.liquidation.math.scale_seizures_to_received ()
        [ControllerAeneas.Proofs.exValidSeizeEntry]
        50000000000000000000#i128 100000000000000000000#i128 = ok scaled ∧
      scaled = [e'] ∧
      e'.hub_asset = ControllerAeneas.Proofs.exKey ∧
      e'.scaled_amount.val = 525 * 10^26 ∧
      e'.scaled_amount.val < ControllerAeneas.Proofs.exValidSeizeEntry.scaled_amount.val) ∧
    (let accWithDebt : types.Account :=
        { ControllerAeneas.Proofs.exAcc with
          borrow_positions := [(ControllerAeneas.Proofs.exKey,
            { scaled_amount := 1000000000000000000000000000#i128 })] }
      let totalsSocialize : risk.totals.AccountRiskTotals :=
        { total_collateral := 4000000000000000000#i128, ltv_collateral := 3000000000000000000#i128,
          weighted_collateral := 3200000000000000000#i128, total_debt := 10000000000000000000#i128,
          health_factor := 320000000000000000#i128 }
      let totalsNoSocialize : risk.totals.AccountRiskTotals :=
        { total_collateral := 6000000000000000000#i128, ltv_collateral := 4500000000000000000#i128,
          weighted_collateral := 4800000000000000000#i128, total_debt := 10000000000000000000#i128,
          health_factor := 480000000000000000#i128 }
      positions.liquidation.apply.check_bad_debt_after_liquidation ()
        ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsSocialize =
        positions.liquidation.bad_debt.execute_bad_debt_cleanup ()
          ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsSocialize ∧
      positions.liquidation.apply.check_bad_debt_after_liquidation ()
        ControllerAeneas.Proofs.exCtx 1#u64 accWithDebt totalsNoSocialize =
        ok ControllerAeneas.Proofs.exCtx) := by
  constructor
  · have hOk : ControllerAeneas.Proofs.SeizeEntryOk ControllerAeneas.Proofs.exValidSeizeEntry := by
      refine ⟨?_, ?_, ?_, ?_, ?_⟩ <;>
        simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exFeed, ControllerAeneas.Proofs.exIndex]
    obtain ⟨scaled, hScale, -, hForall⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok
      (ControllerAeneas.Proofs.scale_seizures_to_received_spec ()
        [ControllerAeneas.Proofs.exValidSeizeEntry] 50000000000000000000#i128 100000000000000000000#i128
        (by decide) (fun _ e he => by simp at he; subst he; exact hOk))
    rcases hForall ⟨by decide, by decide⟩ with _ | ⟨hHead, _ | _⟩
    rename_i e'
    have hEq := FixedPoint.Spec.IsFloor.unique (by decide) hHead.2.2.2.2.1
      (by unfold FixedPoint.Spec.IsFloor; simp [ControllerAeneas.Proofs.exValidSeizeEntry] :
        FixedPoint.Spec.IsFloor _ _ (525 * 10^26))
    exact ⟨[e'], e', hScale, rfl, hHead.1, hEq, by rw [hEq]; simp [ControllerAeneas.Proofs.exValidSeizeEntry]⟩
  · dsimp only; constructor <;> rw [ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq] <;> simp

theorem host_sac_and_storage_nonvacuous :
    let sacId : Auth.ContractId := 99#256
    let lId : Auth.ContractId := 1#256
    let pId : Auth.ContractId := 2#256
    let storageCtx : LedgerState.StorageContext :=
      { currentContract := sacId, footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 0, persistentMinLiveUntil := 0 }
    let ttlCtx : ContractTtl.Context :=
      { currentContract := (), footprint := fun _ => some .readWrite,
        temporaryMinLiveUntil := 0, persistentMinLiveUntil := 0 }
    let ctx : LedgerState.Context :=
      { storage := storageCtx, time := { sequence := 10, maxLiveUntil := 6311999 },
        source := 0#256, ttlContext := ttlCtx }
    let lInit : SacContractBalance.BalanceValue := ⟨1000, true, false⟩
    let pInit : SacContractBalance.BalanceValue := ⟨500, true, false⟩
    let initStore : LedgerState.Store := fun slot =>
      if slot = storageCtx.slot .instance SacMetadata.assetKey then
        some ⟨SacMetadata.encodeAsset .native, none⟩
      else if slot = storageCtx.slot .instance SacMetadata.metadataKey then
        some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key lId) then
        some ⟨SacContractBalance.encode lInit, some 1000000⟩
      else if slot = storageCtx.slot .persistent (SacContractBalance.key pId) then
        some ⟨SacContractBalance.encode pInit, some 1000000⟩
      else none
    let initTtl : ContractTtl.State := fun slot =>
      if slot = ttlCtx.slot .persistent (.instance sacId) then
        some ⟨.instance .stellarAsset, some 1000000⟩
      else none
    let initAuth : SourceAccountAuth.State :=
      { source := 0#256, frames := [⟨sacId, "transfer", []⟩, ⟨lId, "liquidate", []⟩], trackers := [] }
    let env : EnvState :=
      { ctx := ctx, state := { store := initStore, auth := initAuth, contractTtl := initTtl, events := #[] } }
    let dummyReq : LiquidationExecutionRequest :=
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
        ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 250#i128 }
    ∃ live e2 e3,
      lId ≠ pId ∧
      HostBridge.requireAuth env (.contract lId) = ok env ∧
      StellarAsset.extend env.ctx env.state = .ok live ∧
      HostBridge.runAtomic (liquidateExecutionFlow (.account 5#256) (.contract pId)) env dummyReq =
        (.fail .panic, env) ∧
      HostBridge.storageSet env .persistent accountCodec 7 ControllerAeneas.Proofs.exAcc = ok e2 ∧
      HostBridge.storageGet e2 .persistent accountCodec 7 = ok (some ControllerAeneas.Proofs.exAcc) ∧
      HostBridge.emitEvent e2 [.symbol "liquidate".toUTF8] (.int128 .signed (250#i128).bv) = ok e3 ∧
      e3.state.events.toList =
        [⟨sacId, [.symbol "liquidate".toUTF8], .int128 .signed (250#i128).bv, false, true⟩] ∧
      SacContractBalance.read e3.ctx.storage e3.state.store lId = .ok (some lInit) ∧
      SacContractBalance.read e3.ctx.storage e3.state.store pId = .ok (some pInit) := by
  intro sacId lId pId storageCtx ttlCtx ctx lInit pInit initStore initTtl initAuth env dummyReq
  have hNeLP : lId ≠ pId := by decide
  have hBalNe : SacContractBalance.key pId ≠ SacContractBalance.key lId := fun h =>
    SacConservation.sacSlot_ne_of_ne hNeLP.symm storageCtx (by simp [Storage.Context.slot, h])
  have hReadL0 : SacContractBalance.read storageCtx initStore lId = .ok (some lInit) :=
    ConcreteWitness.sacBalanceRead_at (entryTtl := some 1000000) (fun _ => rfl)
      (by simp [SacContractBalance.Fits, lInit]) (by simp [initStore, Storage.Context.slot])
  have hReadP0 : SacContractBalance.read storageCtx initStore pId = .ok (some pInit) :=
    ConcreteWitness.sacBalanceRead_at (entryTtl := some 1000000) (fun _ => rfl)
      (by simp [SacContractBalance.Fits, pInit]) (by simp [initStore, Storage.Context.slot, hBalNe])
  have hExtEq : StellarAsset.extend env.ctx env.state = .ok env.state :=
    ConcreteWitness.sacExtend_at_ttl (tok := sacId) (ttl := 1000000)
      rfl (fun _ => rfl) (by simp [env, ctx])
      (by simp [env, initTtl, ttlCtx, Storage.Context.slot, ContractTtl.slot])
      (fun cid ref => by simp [env, initStore, storageCtx, Storage.Context.slot, SacContractBalance.key])
      (fun ref => by simp [env, initTtl, ttlCtx, Storage.Context.slot, ContractTtl.slot])
  obtain ⟨e2, hSet, hSetCtx, _, _, _, hSetEv, _⟩ :
      ∃ e2, HostBridge.storageSet env .persistent accountCodec 7 ControllerAeneas.Proofs.exAcc = ok e2 ∧
        e2.ctx = env.ctx ∧ e2.state.auth = env.state.auth ∧ e2.state.contractTtl = env.state.contractTtl ∧
        e2.state.signedAuthorization = env.state.signedAuthorization ∧ e2.state.events = env.state.events ∧
        ∀ other, other ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey 7) →
          e2.state.store other = env.state.store other :=
    ⟨_, ConcreteWitness.storageSet_ok env .persistent accountCodec 7 ControllerAeneas.Proofs.exAcc (fun _ => rfl)⟩
  have hFitEx : AccountHandlesFit ControllerAeneas.Proofs.exAcc :=
    ⟨by simp [ControllerAeneas.Proofs.exAcc],
     fun p hp => by simp [ControllerAeneas.Proofs.exAcc, ControllerAeneas.Proofs.exKey] at hp; rcases hp with rfl; norm_num,
     fun _ hp => by simp [ControllerAeneas.Proofs.exAcc] at hp⟩
  obtain ⟨e3, hEmit, hEvList⟩ := HostBridge.emitEvent_appends e2 [.symbol "liquidate".toUTF8]
    (.int128 .signed (250#i128).bv)
  obtain ⟨hEvCtx, hEvStore⟩ := HostBridge.emitEvent_preserves_ctx_and_store hEmit
  have hRead3 : ∀ id v, SacContractBalance.read env.ctx.storage env.state.store id = .ok (some v) →
      SacContractBalance.read e3.ctx.storage e3.state.store id = .ok (some v) := fun id _ hR => by
    rw [hEvCtx, hSetCtx, hEvStore, SacContractBalance.read_congr_slot
      (HostBridge.storageSet_preserves_other_slots hSet _ (accountCodec_slot_ne_sac_slot env.ctx.storage 7 id).symm)]
    exact hR
  exact ⟨env.state, e2, e3, hNeLP,
    ConcreteWitness.requireAuth_direct_invoker env lId rfl rfl (by decide) rfl, hExtEq,
    liquidateExecutionFlow_unauthorized_rollback 5#256 (.contract pId) env dummyReq rfl (by simp [env, initAuth]) (by decide),
    hSet, HostBridge.storageGet_after_set hSet (accountCodec_roundtrip_of_handlesFit hFitEx), hEmit,
    by rw [hEvList, hSetEv, hSetCtx]; rfl, hRead3 lId lInit hReadL0, hRead3 pId pInit hReadP0⟩

theorem constructive_account_mutation_and_transfer_nonvacuous :
    let exKey2 : types.HubAssetKey := { hub_id := 0#u32, asset := (8 : Nat) }
    let exRepayEntry2 : types.RepayEntry :=
      { ControllerAeneas.Proofs.exRepayEntry with hub_asset := exKey2 }
    let exPos2 : types.AccountPositionRaw :=
      { scaled_amount := 500000000000000000000000000000#i128, liquidation_threshold := 8000#u32,
        liquidation_bonus := 500#u32, loan_to_value := 7500#u32, liquidation_fees := 1000#u32 }
    let exDebt1 : types.DebtPositionRaw := { scaled_amount := 200000000000000000000000000000#i128 }
    let exDebt2 : types.DebtPositionRaw := { scaled_amount := 300000000000000000000000000000#i128 }
    let acc : types.Account :=
      { owner := (1 : Nat), spoke_id := 1#u32,
        supply_positions := [(ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos), (exKey2, exPos2)],
        borrow_positions := [(ControllerAeneas.Proofs.exKey, exDebt1), (exKey2, exDebt2)] }
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry]
        ControllerAeneas.Proofs.exKey.asset = ok (10^9) ∧
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry] 999 = fail .assertionFailure ∧
    deriveRepayTransferAmount [ControllerAeneas.Proofs.exRepayEntry, exRepayEntry2]
        ControllerAeneas.Proofs.exKey.asset = fail .assertionFailure ∧
    ∃ midAcc socAcc,
      applyLiquidationToAccount acc
        [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] false =
          ok midAcc ∧
      applyLiquidationToAccount acc
        [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] true =
          ok socAcc ∧
      midAcc.owner = acc.owner ∧ midAcc.spoke_id = acc.spoke_id ∧
      midAcc.supply_positions =
        [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }),
         (exKey2, exPos2)] ∧
      midAcc.borrow_positions =
        [(ControllerAeneas.Proofs.exKey, { scaled_amount := 100000000000000000000000000000#i128 }),
         (exKey2, exDebt2)] ∧
      socAcc.owner = acc.owner ∧ socAcc.spoke_id = acc.spoke_id ∧
      socAcc.supply_positions = midAcc.supply_positions ∧ socAcc.borrow_positions = [] ∧
      accountCodec.decodeValue (accountCodec.encodeValue midAcc) = .ok midAcc ∧
      accountCodec.decodeValue (accountCodec.encodeValue socAcc) = .ok socAcc := by
  intro exKey2 exRepayEntry2 exPos2 exDebt1 exDebt2 acc
  have hKeyEq : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true := by decide
  have hKeyNe : hubAssetKeyBEq ControllerAeneas.Proofs.exKey exKey2 = false := by decide
  have hTrySup := ResultLemmas.tryMkOpt_i128_eq (v := 895000000000000000000000000000)
    (c := 895000000000000000000000000000#i128) (by norm_num)
  have hTryDebt := ResultLemmas.tryMkOpt_i128_eq (v := 100000000000000000000000000000)
    (c := 100000000000000000000000000000#i128) (by norm_num)
  have hSupPos1 : applySupplyPos [ControllerAeneas.Proofs.exValidSeizeEntry]
      (ControllerAeneas.Proofs.exKey, ControllerAeneas.Proofs.exPos) =
      ok (ControllerAeneas.Proofs.exKey,
        { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }) := by
    unfold applySupplyPos
    simp only [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq, List.filter_cons,
      List.filter_nil, ↓reduceIte, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, add_zero,
      ControllerAeneas.Proofs.exPos]; norm_num; rw [hTrySup]
  have hSupPos2 : applySupplyPos [ControllerAeneas.Proofs.exValidSeizeEntry] (exKey2, exPos2) = ok (exKey2, exPos2) := by
    unfold applySupplyPos
    simp only [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyNe, List.filter_cons,
      List.filter_nil, Bool.false_eq_true, ↓reduceIte, List.map_nil, List.sum_nil, exPos2]; norm_num
  have hSupApply : applySupplySeizures acc.supply_positions [ControllerAeneas.Proofs.exValidSeizeEntry] =
      ok [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }),
          (exKey2, exPos2)] := by
    unfold applySupplySeizures
    rw [show ([ControllerAeneas.Proofs.exValidSeizeEntry].all _) = true by
      simp [acc, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq]]
    simp only [↓reduceIte, acc, resultMapM, hSupPos1, hSupPos2, bind_ok]
  have hDebtPos1 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry] (ControllerAeneas.Proofs.exKey, exDebt1) =
      ok (ControllerAeneas.Proofs.exKey, { scaled_amount := 100000000000000000000000000000#i128 }) := by
    unfold applyDebtPos
    have hBurn : computeDebtBurn 200000000000000000000000000000 1000000000000000000000000000 7 1000000000 =
        100000000000000000000000000000 := by unfold computeDebtBurn ControllerAeneas.Proofs.clD; norm_num
    simp only [ControllerAeneas.Proofs.exRepayEntry, hKeyEq, List.filter_cons, List.filter_nil, ↓reduceIte,
      exDebt1, ControllerAeneas.Proofs.exIndex, ControllerAeneas.Proofs.exFeed, List.map_cons, List.map_nil,
      List.sum_cons, List.sum_nil, add_zero]; norm_num; rw [hBurn]; norm_num; rw [hTryDebt]
  have hDebtPos2 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry] (exKey2, exDebt2) = ok (exKey2, exDebt2) := by
    unfold applyDebtPos
    simp only [ControllerAeneas.Proofs.exRepayEntry, hKeyNe, List.filter_cons, List.filter_nil,
      Bool.false_eq_true, ↓reduceIte, exDebt2]; norm_num
  have hDebtApply : applyDebtRepayments acc.borrow_positions [ControllerAeneas.Proofs.exRepayEntry] =
      ok [(ControllerAeneas.Proofs.exKey, { scaled_amount := 100000000000000000000000000000#i128 }), (exKey2, exDebt2)] := by
    unfold applyDebtRepayments
    rw [show ([ControllerAeneas.Proofs.exRepayEntry].all _) = true by simp [acc, ControllerAeneas.Proofs.exRepayEntry, hKeyEq]]
    simp only [↓reduceIte, acc, resultMapM, hDebtPos1, hDebtPos2, bind_ok]
  let midAcc : types.Account :=
    { owner := acc.owner, spoke_id := acc.spoke_id,
      supply_positions := [(ControllerAeneas.Proofs.exKey,
          { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }), (exKey2, exPos2)],
      borrow_positions := [(ControllerAeneas.Proofs.exKey,
          { scaled_amount := 100000000000000000000000000000#i128 }), (exKey2, exDebt2)] }
  let socAcc : types.Account := { midAcc with borrow_positions := [] }
  have hMid : applyLiquidationToAccount acc [ControllerAeneas.Proofs.exRepayEntry]
      [ControllerAeneas.Proofs.exValidSeizeEntry] false = ok midAcc := by
    simp [applyLiquidationToAccount, hSupApply, hDebtApply, midAcc]
  have hSoc : applyLiquidationToAccount acc [ControllerAeneas.Proofs.exRepayEntry]
      [ControllerAeneas.Proofs.exValidSeizeEntry] true = ok socAcc := by
    simp [applyLiquidationToAccount, hSupApply, socAcc, midAcc]
  have hFitAcc : AccountHandlesFit acc := by
    refine ⟨by simp [acc], ?_, ?_⟩ <;>
      (intro p hp; simp [acc, ControllerAeneas.Proofs.exKey, exKey2] at hp; rcases hp with rfl | rfl <;> norm_num)
  exact ⟨by simp [deriveRepayTransferAmount, ControllerAeneas.Proofs.exRepayEntry, ControllerAeneas.Proofs.exKey],
    by simp [deriveRepayTransferAmount, ControllerAeneas.Proofs.exRepayEntry, ControllerAeneas.Proofs.exKey],
    deriveRepayTransferAmount_unsettled_asset_fail _ _
      ⟨exRepayEntry2, by simp, by simp [exRepayEntry2, exKey2, ControllerAeneas.Proofs.exKey]⟩,
    midAcc, socAcc, hMid, hSoc, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl,
    accountCodec_roundtrip_of_handlesFit (applyLiquidationToAccount_preserves_handlesFit hFitAcc hMid),
    accountCodec_roundtrip_of_handlesFit (applyLiquidationToAccount_preserves_handlesFit hFitAcc hSoc)⟩

end NonVacuity

section NegativeAndOverflowRollback

theorem runAtomic_not_ok_rolls_back {α β : Type _}
    {fn : EnvState → α → Result (β × EnvState)} {env : EnvState} {arg : α}
    (hFail : ∀ r, fn env arg ≠ ok r) :
    (HostBridge.runAtomic fn env arg).2 = env ∧
    ∀ v, (HostBridge.runAtomic fn env arg).1 ≠ ok v := by
  unfold HostBridge.runAtomic
  cases hFn : fn env arg with
  | ret p => exact absurd hFn (hFail p)
  | vis e _ => cases e with | fail _ => simp [Result.match.vis]
  | div => simp [Result.match.div]

theorem liquidatePlanFlow_empty_or_nonpos_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hBad : (req.payments : List _) = [] ∨ ∃ p ∈ (req.payments : List _), p.2.val ≤ 0) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v :=
  runAtomic_not_ok_rolls_back fun _ hr =>
    let ⟨_, _, hr1⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
    let ⟨pc, hP, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr1
    ControllerAeneas.Proofs.build_liquidation_plan_empty_or_nonpos_fail () req.account req.payments req.ctx hBad pc hP

theorem liquidatePlanFlow_i128_min_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hMin : ∃ p ∈ (req.payments : List _), p.2.val = -2^127) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v :=
  liquidatePlanFlow_empty_or_nonpos_rolls_back liquidator poolAddr env req
    (Or.inr (let ⟨p, hp, _⟩ := hMin; ⟨p, hp, by omega⟩))

theorem liquidatePlanFlow_overflow_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hOverflow : ∃ k, ControllerAeneas.Proofs.keyPaymentSum req.payments k ≥ 2^127) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v :=
  runAtomic_not_ok_rolls_back fun _ hr =>
    let ⟨_, _, hr1⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
    let ⟨pc, hP, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr1
    ControllerAeneas.Proofs.build_liquidation_plan_overflow_fail () req.account req.payments req.ctx hOverflow pc hP

theorem liquidateExecutionFlow_empty_or_nonpos_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hBad : (req.payments : List _) = [] ∨ ∃ p ∈ (req.payments : List _), p.2.val ≤ 0) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v :=
  runAtomic_not_ok_rolls_back fun _ hr =>
    let ⟨_, _, hr1⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
    let ⟨pc, hP, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr1
    ControllerAeneas.Proofs.build_liquidation_plan_empty_or_nonpos_fail () req.account req.payments req.ctx hBad pc hP

theorem liquidateExecutionFlow_i128_min_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hMin : ∃ p ∈ (req.payments : List _), p.2.val = -2^127) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v :=
  liquidateExecutionFlow_empty_or_nonpos_rolls_back liquidator poolAddr env req
    (Or.inr (let ⟨p, hp, _⟩ := hMin; ⟨p, hp, by omega⟩))

theorem liquidateExecutionFlow_overflow_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hOverflow : ∃ k, ControllerAeneas.Proofs.keyPaymentSum req.payments k ≥ 2^127) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v :=
  runAtomic_not_ok_rolls_back fun _ hr =>
    let ⟨_, _, hr1⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
    let ⟨pc, hP, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr1
    ControllerAeneas.Proofs.build_liquidation_plan_overflow_fail () req.account req.payments req.ctx hOverflow pc hP

end NegativeAndOverflowRollback

section CreditAndFullClose

structure SpokeUsageState where
  suppliedScaled : Std.I128
  borrowedScaled : Std.I128
  deriving DecidableEq

def spokeUsageCodec :
    Storage.Codec (Nat × types.HubAssetKey) RuntimeVal SpokeUsageState RuntimeVal HostError where
  encodeKey k := StorageCodecs.taggedKey "SpokeUsage"
    [.u32 (BitVec.ofNat 32 k.1), .u32 k.2.hub_id.bv, .u64 (BitVec.ofNat 64 k.2.asset)]
  encodeValue u := .vector [.int128 .signed u.suppliedScaled.bv, .int128 .signed u.borrowedScaled.bv]
  decodeValue
    | .vector [.int128 .signed sup, .int128 .signed bor] => .ok { suppliedScaled := ⟨sup⟩, borrowedScaled := ⟨bor⟩ }
    | _ => .error HostError.unexpectedType

theorem spokeUsageCodec_roundtrip (u : SpokeUsageState) :
    spokeUsageCodec.decodeValue (spokeUsageCodec.encodeValue u) = .ok u := by rcases u with ⟨_, _⟩; rfl

theorem spokeUsageCodec_key_ne_accountCodec_key (sk : Nat × types.HubAssetKey) (accId : Nat) :
    spokeUsageCodec.encodeKey sk ≠ accountCodec.encodeKey accId :=
  StorageCodecs.tagged_ne_of_tag_ne _ _ (by decide)

theorem spokeUsageCodec_key_ne_sac_key (sk : Nat × types.HubAssetKey) (owner : Auth.ContractId) :
    spokeUsageCodec.encodeKey sk ≠ SacContractBalance.key owner :=
  StorageCodecs.tagged_ne_sacBalanceKey "SpokeUsage" _ owner (by decide)

theorem spokeUsageCodec_slot_ne_account_slot (ctx : LedgerState.StorageContext)
    (sk : Nat × types.HubAssetKey) (accId : Nat) :
    ctx.slot .persistent (spokeUsageCodec.encodeKey sk) ≠
      ctx.slot .persistent (accountCodec.encodeKey accId) :=
  fun h => spokeUsageCodec_key_ne_accountCodec_key sk accId (congrArg Storage.Slot.key h)

theorem spokeUsageCodec_slot_ne_sac_slot (ctx : LedgerState.StorageContext)
    (sk : Nat × types.HubAssetKey) (owner : Auth.ContractId) :
    ctx.slot .persistent (spokeUsageCodec.encodeKey sk) ≠
      ctx.slot .persistent (SacContractBalance.key owner) :=
  fun h => spokeUsageCodec_key_ne_sac_key sk owner (congrArg Storage.Slot.key h)

def creditSplitForEntry (e : types.SeizeEntry) : Result (Int × Int × Int) := do
  let (fee, liq) ← positions.liquidation.math.split_seized_shares ()
    e.scaled_amount e.bonus_scaled e.liquidation_fees
  ok (e.scaled_amount.val, liq.val, fee.val)

def creditExistingSup (k : types.HubAssetKey) (liqShares : Int) :
    List (types.HubAssetKey × types.AccountPositionRaw) →
    Result (List (types.HubAssetKey × types.AccountPositionRaw))
  | [] => ok []
  | p :: ps => do
    let rest ← creditExistingSup k liqShares ps
    if hubAssetKeyBEq p.1 k then
      match IScalar.tryMkOpt .I128 (p.2.scaled_amount.val + liqShares) with
      | some nextScaled => ok ((p.1, { p.2 with scaled_amount := nextScaled }) :: rest)
      | none => fail .integerOverflow
    else ok (p :: rest)

def bpsToU32 (b : math.fp.Bps) : Option Std.U32 :=
  if 0 ≤ b.val ∧ b.val < 2^32 then some ⟨BitVec.ofNat 32 b.val.toNat⟩ else none

def initNewReceiverPos (liqShares : Int) (listingCfg : types.AssetConfig) :
    Option types.AccountPositionRaw :=
  match IScalar.tryMkOpt .I128 liqShares, bpsToU32 listingCfg.liquidation_threshold,
      bpsToU32 listingCfg.liquidation_bonus, bpsToU32 listingCfg.loan_to_value,
      bpsToU32 listingCfg.liquidation_fees with
  | some nextScaled, some lt, some lb, some ltv, some lf =>
    some { scaled_amount := nextScaled, liquidation_threshold := lt,
           liquidation_bonus := lb, loan_to_value := ltv, liquidation_fees := lf }
  | _, _, _, _, _ => none

def creditReceiverSupplyEntry (sups : List (types.HubAssetKey × types.AccountPositionRaw))
    (k : types.HubAssetKey) (liqShares : Int) (listingCfg : types.AssetConfig) :
    Result (List (types.HubAssetKey × types.AccountPositionRaw)) := do
  if liqShares < 0 then fail .assertionFailure
  else if liqShares = 0 then ok sups
  else
    match sups.find? (fun p => hubAssetKeyBEq p.1 k) with
    | some _ => creditExistingSup k liqShares sups
    | none =>
      match initNewReceiverPos liqShares listingCfg with
      | some newPos => ok (sups ++ [(k, newPos)])
      | none => fail .integerOverflow

def applyCreditSeizuresLoop (spokeId : Std.U32)
    (listingCfgOf : types.HubAssetKey → types.AssetConfig) :
    List types.SeizeEntry → types.Account → EnvState →
    Result (types.Account × List (types.HubAssetKey × Int × Int × Int) × EnvState)
  | [], recAcc, e => ok (recAcc, [], e)
  | s :: rest, recAcc, e => do
    let (deb, cred, fee) ← creditSplitForEntry s
    let nextSups ← creditReceiverSupplyEntry recAcc.supply_positions s.hub_asset cred (listingCfgOf s.hub_asset)
    let recAcc1 := { recAcc with supply_positions := nextSups }
    let e1 ←
      if fee = 0 then ok e
      else do
        let optU ← HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, s.hub_asset)
        let u := optU.getD { suppliedScaled := 0#i128, borrowedScaled := 0#i128 }
        let nextSup := u.suppliedScaled.val - fee
        if 0 ≤ nextSup then
          match IScalar.tryMkOpt .I128 nextSup with
          | some ns =>
            HostBridge.storageSet e .persistent spokeUsageCodec (spokeId.val, s.hub_asset)
              { u with suppliedScaled := ns }
          | none => fail .integerOverflow
        else fail .assertionFailure
    let (recFinal, splitsRest, eFinal) ← applyCreditSeizuresLoop spokeId listingCfgOf rest recAcc1 e1
    ok (recFinal, (s.hub_asset, deb, cred, fee) :: splitsRest, eFinal)

structure CreditLiquidationRequest where
  accountId : Nat
  account : types.Account
  receiverId : Nat
  receiver : types.Account
  receiverAuthorized : Bool
  payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  ctx : context.Context
  repayAsset : aeneas_soroban_shim.Address
  receivedUsd : math.fp.Wad
  listingCfgOf : types.HubAssetKey → types.AssetConfig

structure CreditLiquidationOutput where
  plan : positions.liquidation.math.LiquidationPlan
  scaledSeized : List types.SeizeEntry
  splits : List (types.HubAssetKey × Int × Int × Int)
  transferAmount : Int
  nextAccount : types.Account
  nextReceiver : types.Account

noncomputable def liquidateCreditFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest) :
    Result (CreditLiquidationOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  if req.receiverId = req.accountId then fail .assertionFailure
  else if req.receiver.spoke_id ≠ req.account.spoke_id then fail .assertionFailure
  else if !req.receiverAuthorized then fail .panic
  else do
    let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx
    let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
    let scaledSeized ← positions.liquidation.math.scale_seizures_to_received ()
      plan.seized req.receivedUsd plan.repayment.repay_usd
    let midAccount ← applyLiquidationToAccount req.account plan.repayment.repaid scaledSeized false
    let (postTotals, _) ← risk.totals.calculate_account_risk_totals () ctx1
      midAccount.supply_positions midAccount.borrow_positions
    let socializeBadDebt ← positions.liquidation.curve.is_socializable_bad_debt
      postTotals.total_debt postTotals.total_collateral
    let nextAccount ← applyLiquidationToAccount req.account plan.repayment.repaid scaledSeized socializeBadDebt
    let (nextReceiver, splits, e2) ← applyCreditSeizuresLoop req.account.spoke_id req.listingCfgOf
      scaledSeized req.receiver e1
    let e3 ← HostBridge.sacTransfer e2 liquidator poolAddr transferAmount
    let e4 ← HostBridge.storageSet e3 .persistent accountCodec req.accountId nextAccount
    let e5 ← HostBridge.storageSet e4 .persistent accountCodec req.receiverId nextReceiver
    let e6 ← HostBridge.emitEvent e5 [.symbol "liquidate".toUTF8] (.int128 .signed req.receivedUsd.bv)
    ok ({ plan, scaledSeized, splits, transferAmount, nextAccount, nextReceiver }, e6)

theorem liquidateCreditFlow_self_credit_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest)
    (hSelf : req.receiverId = req.accountId) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold liquidateCreditFlow at hr
  obtain ⟨_, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr; simp [hSelf, Result.fail_eq_vis] at hr

theorem liquidateCreditFlow_spoke_mismatch_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest)
    (hMismatch : req.receiver.spoke_id ≠ req.account.spoke_id) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold liquidateCreditFlow at hr
  obtain ⟨_, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  by_cases hSelf : req.receiverId = req.accountId <;> simp [hSelf, hMismatch, Result.fail_eq_vis] at hr

theorem liquidateCreditFlow_receiver_unauthorized_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env : EnvState) (req : CreditLiquidationRequest)
    (hUnauth : req.receiverAuthorized = false) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold liquidateCreditFlow at hr
  obtain ⟨_, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  by_cases hSelf : req.receiverId = req.accountId
  · simp [hSelf, Result.fail_eq_vis] at hr
  · by_cases hMis : req.receiver.spoke_id ≠ req.account.spoke_id <;>
      simp [hSelf, hMis, hUnauth, Result.fail_eq_vis] at hr

private theorem creditExistingSup_preserves (k : types.HubAssetKey) (liqShares : Int) :
    ∀ (sups sups' : List (types.HubAssetKey × types.AccountPositionRaw)),
      creditExistingSup k liqShares sups = ok sups' →
      ((∀ k' pos, (k', pos) ∈ sups →
        ∃ pos', (k', pos') ∈ sups' ∧
          (k' = k → pos'.scaled_amount.val = pos.scaled_amount.val + liqShares) ∧
          pos'.liquidation_threshold = pos.liquidation_threshold ∧
          pos'.liquidation_bonus = pos.liquidation_bonus ∧
          pos'.loan_to_value = pos.loan_to_value ∧
          pos'.liquidation_fees = pos.liquidation_fees) ∧
      sups'.map Prod.fst = sups.map Prod.fst) := by
  intro sups; induction sups with
  | nil =>
    intro sups' h; simp only [creditExistingSup, ok.injEq] at h; subst h
    exact ⟨fun _ _ hMem => by simp at hMem, rfl⟩
  | cons p ps ih =>
    intro sups' h; unfold creditExistingSup at h
    obtain ⟨rest, hRest, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨ihPres, ihKeys⟩ := ih rest hRest
    by_cases hEq : hubAssetKeyBEq p.1 k = true
    · simp only [hEq, ↓reduceIte] at h
      have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (p.2.scaled_amount.val + liqShares)
      cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (p.2.scaled_amount.val + liqShares) with
      | none => simp [hOpt, Result.fail_eq_vis] at h
      | some nextScaled =>
        rw [hOpt] at hMk h; simp only [ok.injEq] at h; subst h
        refine ⟨fun k' pos hMem => ?_, by simp [ihKeys]⟩
        rcases List.mem_cons.mp hMem with hHd | hTl
        · cases hHd; exact ⟨{ pos with scaled_amount := nextScaled }, List.mem_cons_self, fun _ => hMk.1, rfl, rfl, rfl, rfl⟩
        · obtain ⟨pos', hIn, hR⟩ := ihPres k' pos hTl
          exact ⟨pos', List.mem_cons_of_mem _ hIn, hR⟩
    · simp only [hEq, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h; subst h
      refine ⟨fun k' pos hMem => ?_, by simp [ihKeys]⟩
      rcases List.mem_cons.mp hMem with hHd | hTl
      · cases hHd
        exact ⟨pos, List.mem_cons_self,
          fun hK => absurd ((hubAssetKeyBEq_eq_true_iff k' k').mpr rfl) (hK ▸ hEq), rfl, rfl, rfl, rfl⟩
      · obtain ⟨pos', hIn, hR⟩ := ihPres k' pos hTl
        exact ⟨pos', List.mem_cons_of_mem _ hIn, hR⟩

theorem creditReceiverSupplyEntry_preserves_stamps
    (sups sups' : List (types.HubAssetKey × types.AccountPositionRaw))
    (k : types.HubAssetKey) (liqShares : Int) (cfg : types.AssetConfig)
    (h : creditReceiverSupplyEntry sups k liqShares cfg = ok sups') :
    ∀ k' pos, (k', pos) ∈ sups →
      ∃ pos', (k', pos') ∈ sups' ∧
        pos'.liquidation_threshold = pos.liquidation_threshold ∧
        pos'.liquidation_bonus = pos.liquidation_bonus ∧
        pos'.loan_to_value = pos.loan_to_value ∧
        pos'.liquidation_fees = pos.liquidation_fees := by
  unfold creditReceiverSupplyEntry at h
  by_cases hNeg : liqShares < 0
  · simp [hNeg, Result.fail_eq_vis] at h
  · simp only [hNeg, ↓reduceIte] at h
    by_cases hZero : liqShares = 0
    · simp only [hZero, ↓reduceIte, ok.injEq] at h; subst h
      exact fun _ pos hMem => ⟨pos, hMem, rfl, rfl, rfl, rfl⟩
    · simp only [hZero, ↓reduceIte] at h
      cases hf : sups.find? (fun p => hubAssetKeyBEq p.1 k) with
      | some _ =>
        rw [hf] at h; dsimp only at h
        intro k' pos hMem
        obtain ⟨pos', hIn, _, hR⟩ := (creditExistingSup_preserves k liqShares sups sups' h).1 k' pos hMem
        exact ⟨pos', hIn, hR⟩
      | none =>
        rw [hf] at h; dsimp only at h
        cases hInit : initNewReceiverPos liqShares cfg with
        | none => simp [hInit, Result.fail_eq_vis] at h
        | some newPos =>
          simp only [hInit, ok.injEq] at h; subst h
          exact fun _ pos hMem => ⟨pos, List.mem_append_left _ hMem, rfl, rfl, rfl, rfl⟩

def creditFeeForKey (splits : List (types.HubAssetKey × Int × Int × Int))
    (k : types.HubAssetKey) : Int :=
  ((splits.filter (fun t => hubAssetKeyBEq t.1 k)).map (fun t => t.2.2.2)).sum

private theorem creditReceiverSupplyEntry_preserves_asset_fits
    (sups sups' : List (types.HubAssetKey × types.AccountPositionRaw))
    (k : types.HubAssetKey) (liqShares : Int) (cfg : types.AssetConfig)
    (h : creditReceiverSupplyEntry sups k liqShares cfg = ok sups')
    (hSups : ∀ p ∈ sups, p.1.asset < 2^64) (hk : k.asset < 2^64) :
    ∀ p ∈ sups', p.1.asset < 2^64 := by
  unfold creditReceiverSupplyEntry at h
  by_cases hNeg : liqShares < 0
  · simp [hNeg, Result.fail_eq_vis] at h
  · simp only [hNeg, ↓reduceIte] at h
    by_cases hZero : liqShares = 0
    · simp only [hZero, ↓reduceIte, ok.injEq] at h; subst h; exact hSups
    · simp only [hZero, ↓reduceIte] at h
      cases hFind : sups.find? (fun p => hubAssetKeyBEq p.1 k) with
      | none =>
        rw [hFind] at h; dsimp only at h
        cases hInit : initNewReceiverPos liqShares cfg with
        | none => simp [hInit, Result.fail_eq_vis] at h
        | some newPos =>
          simp only [hInit, ok.injEq] at h; subst h
          intro p hp; rcases List.mem_append.mp hp with hp0 | hp1
          · exact hSups p hp0
          · simp only [List.mem_singleton] at hp1; subst hp1; exact hk
      | some _ =>
        rw [hFind] at h; dsimp only at h
        have hKeys := (creditExistingSup_preserves k liqShares sups sups' h).2
        intro p hp
        have hIn : p.1 ∈ sups.map Prod.fst := hKeys ▸ List.mem_map_of_mem (f := Prod.fst) hp
        obtain ⟨q, hq, hqEq⟩ := List.mem_map.mp hIn
        exact hqEq ▸ hSups q hq

private theorem scale_seizures_to_received_hub_assets
    (seized scaled : List types.SeizeEntry) (rcvUsd repUsd : math.fp.Wad)
    (h : positions.liquidation.math.scale_seizures_to_received () seized rcvUsd repUsd = ok scaled) :
    ∀ y ∈ scaled, ∃ x ∈ seized, y.hub_asset = x.hub_asset := by
  unfold positions.liquidation.math.scale_seizures_to_received at h
  rw [ControllerAeneas.Proofs.wad_le] at h; simp only [bind_ok] at h
  by_cases hPlanNonPos : repUsd.val ≤ (math.fp.Wad.ZERO : Std.I128).val
  · simp only [hPlanNonPos, decide_true, ↓reduceIte, aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone, SorobanLeanAeneas.SdkModels.Vec.clone, ok.injEq] at h
    subst h; exact fun y hy => ⟨y, hy, rfl⟩
  · simp only [hPlanNonPos, decide_false, Bool.false_eq_true, ↓reduceIte, ControllerAeneas.Proofs.wad_ge, bind_ok] at h
    by_cases hGe : repUsd.val ≤ rcvUsd.val
    · simp only [hGe, decide_true, ↓reduceIte, aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone, SorobanLeanAeneas.SdkModels.Vec.clone, ok.injEq] at h
      subst h; exact fun y hy => ⟨y, hy, rfl⟩
    · simp only [hGe, decide_false, Bool.false_eq_true, ↓reduceIte,
        aeneas_soroban_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, aeneas_soroban_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok] at h
      have hLoopInv : ∀ (l acc : List types.SeizeEntry),
          (∀ y ∈ acc, ∃ x ∈ seized, y.hub_asset = x.hub_asset) → (∀ x ∈ l, x ∈ seized) →
          positions.liquidation.math.scale_seizures_to_received_loop l () rcvUsd repUsd acc = ok scaled →
          ∀ y ∈ scaled, ∃ x ∈ seized, y.hub_asset = x.hub_asset := by
        intro l; induction l with
        | nil =>
          intro acc hAcc _ hL; rw [ControllerAeneas.Proofs.scale_loop_nil, ok.injEq] at hL; subst hL; exact hAcc
        | cons x rest ih =>
          intro acc hAcc hSub hL; rw [ControllerAeneas.Proofs.scale_loop_cons] at hL
          obtain ⟨e', hScaleE, hL⟩ := ControllerAeneas.Proofs.pl_bind_ok hL
          have hHakEq : e'.hub_asset = x.hub_asset := by
            unfold ControllerAeneas.Proofs.scaleEntry at hScaleE
            iterate 6 obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            simp only [ok.injEq] at hScaleE; rw [← hScaleE]
          refine ih (acc ++ [e']) (fun y hy => ?_) (fun z hz => hSub z (List.mem_cons_of_mem _ hz)) hL
          rcases List.mem_append.mp hy with hy0 | hy1
          · exact hAcc y hy0
          · simp only [List.mem_singleton] at hy1; subst hy1; exact ⟨x, hSub x List.mem_cons_self, hHakEq⟩
      exact hLoopInv seized [] (fun _ hNil => by simp at hNil) (fun _ hx => hx) h

private theorem applyCreditSeizuresLoop_spec (spokeId : Std.U32)
    (listingCfgOf : types.HubAssetKey → types.AssetConfig) :
    ∀ (l : List types.SeizeEntry) (_hSKeys : ∀ s ∈ l, s.hub_asset.asset < 2^64)
      (recAcc recAcc' : types.Account)
      (e e' : EnvState) (splits : List (types.HubAssetKey × Int × Int × Int)),
      applyCreditSeizuresLoop spokeId listingCfgOf l recAcc e = ok (recAcc', splits, e') →
      e'.ctx = e.ctx ∧
      recAcc'.owner = recAcc.owner ∧
      recAcc'.spoke_id = recAcc.spoke_id ∧
      recAcc'.borrow_positions = recAcc.borrow_positions ∧
      (AccountHandlesFit recAcc → AccountHandlesFit recAcc') ∧
      (∀ k pos, (k, pos) ∈ (recAcc.supply_positions : List _) →
        ∃ pos', (k, pos') ∈ (recAcc'.supply_positions : List _) ∧
          pos'.liquidation_threshold = pos.liquidation_threshold ∧
          pos'.liquidation_bonus = pos.liquidation_bonus ∧
          pos'.loan_to_value = pos.loan_to_value ∧
          pos'.liquidation_fees = pos.liquidation_fees) ∧
      splits.map Prod.fst = l.map (·.hub_asset) ∧
      (∀ t ∈ splits, t.2.1 = t.2.2.1 + t.2.2.2 ∧ 0 ≤ t.2.2.1 ∧ 0 ≤ t.2.2.2) ∧
      (∀ k, k.asset < 2^64 → k ∉ l.map (·.hub_asset) →
        HostBridge.storageGet e' .persistent spokeUsageCodec (spokeId.val, k) =
          HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k)) ∧
      (∀ slot, slot.durability ≠ .temporary →
        (∀ k, slot ≠ e.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (spokeId.val, k))) →
        e'.state.store slot = e.state.store slot) ∧
      (∀ k u0, k.asset < 2^64 →
        HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k) = ok (some u0) →
        ∃ u1, HostBridge.storageGet e' .persistent spokeUsageCodec (spokeId.val, k) = ok (some u1) ∧
          u1.suppliedScaled.val = u0.suppliedScaled.val - creditFeeForKey splits k ∧
          u1.borrowedScaled = u0.borrowedScaled) := by
  intro l; induction l with
  | nil =>
    intro _ recAcc recAcc' e e' splits h
    simp only [applyCreditSeizuresLoop, ok.injEq, Prod.mk.injEq] at h; rcases h with ⟨rfl, rfl, rfl⟩
    exact ⟨rfl, rfl, rfl, rfl, id, fun _ pos hp => ⟨pos, hp, rfl, rfl, rfl, rfl⟩,
      rfl, fun _ ht => by simp at ht, fun _ _ _ => rfl, fun _ _ _ => rfl,
      fun _ u0 _ hu0 => ⟨u0, hu0, by simp [creditFeeForKey], rfl⟩⟩
  | cons s rest ih =>
    intro hSKeys recAcc recAcc' e e' splits h
    have hSAsset : s.hub_asset.asset < 2^64 := hSKeys s List.mem_cons_self
    unfold applyCreditSeizuresLoop at h
    obtain ⟨⟨deb, cred, fee⟩, hSplit, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    unfold creditSplitForEntry at hSplit
    obtain ⟨⟨feeR, liqR⟩, hSplitRaw, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hSplit
    simp at hRet; rcases hRet with ⟨rfl, rfl, rfl⟩
    obtain ⟨hCons, hFee0, _, hLiq0, _, _, _, _⟩ :=
      ControllerAeneas.Proofs.split_seized_shares_ok_conservation ()
        s.scaled_amount s.bonus_scaled feeR liqR s.liquidation_fees hSplitRaw
    obtain ⟨nextSups, hNextSups, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨e1, he1, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨⟨recFinal, splitsRest, eFinal⟩, hRest, hRet2⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    simp at hRet2; rcases hRet2 with ⟨rfl, rfl, rfl⟩
    have he1Props : e1.ctx = e.ctx ∧
        (∀ k', k'.asset < 2^64 → k' ≠ s.hub_asset →
          HostBridge.storageGet e1 .persistent spokeUsageCodec (spokeId.val, k') =
            HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k')) ∧
        (∀ slot, slot.durability ≠ .temporary →
          slot ≠ e.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (spokeId.val, s.hub_asset)) →
          e1.state.store slot = e.state.store slot) ∧
        (∀ k u0, k.asset < 2^64 →
          HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k) = ok (some u0) →
          ∃ u1, HostBridge.storageGet e1 .persistent spokeUsageCodec (spokeId.val, k) = ok (some u1) ∧
            u1.suppliedScaled.val = u0.suppliedScaled.val - (if hubAssetKeyBEq s.hub_asset k then feeR.val else 0) ∧
            u1.borrowedScaled = u0.borrowedScaled) := by
      by_cases hF0 : feeR.val = 0
      · simp only [hF0, ↓reduceIte, ok.injEq] at he1; subst he1
        exact ⟨rfl, fun _ _ _ => rfl, fun _ _ _ => rfl, fun _ u0 _ hu0 => ⟨u0, hu0, by split <;> omega, rfl⟩⟩
      · simp only [hF0, ↓reduceIte] at he1
        obtain ⟨optU, hGet, he1⟩ := ControllerAeneas.Proofs.pl_bind_ok he1
        by_cases hPosSup : 0 ≤ (optU.getD { suppliedScaled := 0#i128, borrowedScaled := 0#i128 }).suppliedScaled.val - feeR.val
        · simp only [hPosSup, ↓reduceIte] at he1
          have hMk := IScalar.tryMkOpt_eq IScalarTy.I128
            ((optU.getD { suppliedScaled := 0#i128, borrowedScaled := 0#i128 }).suppliedScaled.val - feeR.val)
          cases hOpt : IScalar.tryMkOpt IScalarTy.I128
              ((optU.getD { suppliedScaled := 0#i128, borrowedScaled := 0#i128 }).suppliedScaled.val - feeR.val) with
          | none => simp [hOpt, Result.fail_eq_vis] at he1
          | some ns =>
            rw [hOpt] at hMk he1; simp only at he1
            have hCtx1 := HostBridge.storageSet_preserves_ctx he1
            have hOtherGet : ∀ k', k'.asset < 2^64 → k' ≠ s.hub_asset →
                HostBridge.storageGet e1 .persistent spokeUsageCodec (spokeId.val, k') =
                  HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k') := fun k' hkFit hk' => by
              refine HostBridge.storageGet_congr_slot (by rw [hCtx1])
                (HostBridge.storageSet_preserves_other_slots he1 _ fun hEq => hk' ?_)
              rcases hSH : s.hub_asset with ⟨sh, sa⟩
              rw [hSH] at hEq hSAsset
              rcases k' with ⟨kh, ka⟩
              dsimp only at hkFit hSAsset
              have hK := congrArg (·.key) hEq
              simp [Storage.Context.slot, spokeUsageCodec, StorageCodecs.taggedKey] at hK
              have hAssetVal := congrArg BitVec.toNat hK.2
              simp only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hkFit, Nat.mod_eq_of_lt hSAsset] at hAssetVal
              exact congrArg₂ types.HubAssetKey.mk (UScalar.eq_of_val_eq (congrArg BitVec.toNat hK.1)) hAssetVal
            refine ⟨hCtx1, hOtherGet, fun slot _ hNe => HostBridge.storageSet_preserves_other_slots he1 slot hNe,
              fun k u0 hkFit hu0 => ?_⟩
            by_cases hkEq : k = s.hub_asset
            · subst hkEq; rw [hGet] at hu0; simp only [ok.injEq] at hu0; subst hu0
              exact ⟨{ u0 with suppliedScaled := ns }, HostBridge.storageGet_after_set he1 (spokeUsageCodec_roundtrip _),
                by simp [(hubAssetKeyBEq_eq_true_iff _ _).mpr rfl, hMk.1], rfl⟩
            · have hBeqF : hubAssetKeyBEq s.hub_asset k = false := by
                cases hb : hubAssetKeyBEq s.hub_asset k with
                | false => rfl
                | true => exact absurd ((hubAssetKeyBEq_eq_true_iff _ _).mp hb).symm hkEq
              exact ⟨u0, (hOtherGet k hkFit hkEq).symm ▸ hu0, by simp [hBeqF], rfl⟩
        · rw [ite_eq_right hPosSup] at he1; simp [Result.fail_eq_vis] at he1
    obtain ⟨hCtxRest, hRecOwn, hRecSpoke, hRecBor, hRecFit, hRecStamps, hMapRest, hSplitRest, hGetRest, hStoreRest, hUsageRest⟩ :=
      ih (fun z hz => hSKeys z (List.mem_cons_of_mem _ hz))
        { recAcc with supply_positions := nextSups } recFinal e1 eFinal splitsRest hRest
    refine ⟨hCtxRest.trans he1Props.1, hRecOwn, hRecSpoke, hRecBor,
      fun hFit => hRecFit ⟨hFit.1, creditReceiverSupplyEntry_preserves_asset_fits recAcc.supply_positions nextSups
        s.hub_asset liqR.val (listingCfgOf s.hub_asset) hNextSups hFit.2.1 hSAsset, hFit.2.2⟩,
      fun k pos hMem => ?_, by simp [hMapRest], fun t ht => ?_,
      fun k hkFit hk => by
        rw [hGetRest k hkFit (fun hMem => hk (by simp [hMem])), he1Props.2.1 k hkFit (fun hEq => hk (by simp [hEq]))],
      fun slot hNonTemp hNonSpoke => by
        rw [hStoreRest slot hNonTemp (fun k => by rw [he1Props.1]; exact hNonSpoke k),
          he1Props.2.2.1 slot hNonTemp (hNonSpoke s.hub_asset)],
      fun k u0 hkFit hu0 => ?_⟩
    · obtain ⟨pos1, h1, st1a, st1b, st1c, st1d⟩ :=
        creditReceiverSupplyEntry_preserves_stamps recAcc.supply_positions nextSups
          s.hub_asset liqR.val (listingCfgOf s.hub_asset) hNextSups k pos hMem
      obtain ⟨pos2, h2, st2a, st2b, st2c, st2d⟩ := hRecStamps k pos1 h1
      exact ⟨pos2, h2, st2a.trans st1a, st2b.trans st1b, st2c.trans st1c, st2d.trans st1d⟩
    · rcases List.mem_cons.mp ht with rfl | htl
      · exact ⟨by dsimp only; omega, hLiq0, hFee0⟩
      · exact hSplitRest t htl
    · obtain ⟨u1, hu1, hu1Sup, hu1Bor⟩ := he1Props.2.2.2 k u0 hkFit hu0
      obtain ⟨u2, hu2, hu2Sup, hu2Bor⟩ := hUsageRest k u1 hkFit hu1
      refine ⟨u2, hu2, ?_, hu2Bor.trans hu1Bor⟩
      have hFeeCons : creditFeeForKey ((s.hub_asset, s.scaled_amount.val, liqR.val, feeR.val) :: splitsRest) k =
          (if hubAssetKeyBEq s.hub_asset k then feeR.val else 0) + creditFeeForKey splitsRest k := by
        unfold creditFeeForKey; cases hb : hubAssetKeyBEq s.hub_asset k <;> simp [hb]
      rw [hFeeCons, hu2Sup, hu1Sup]; omega

theorem liquidateCreditFlow_spec (liquidator poolAddr : StellarAsset.Address)
    (env next : EnvState) (req : CreditLiquidationRequest) (out : CreditLiquidationOutput)
    (hAccIdFit : req.accountId < 2^64) (hRecIdFit : req.receiverId < 2^64)
    (hSupKeys : ((req.account.supply_positions : List _).map Prod.fst).Nodup)
    (hFitAcc : AccountHandlesFit req.account)
    (hFitRec : AccountHandlesFit req.receiver)
    (hFlow : liquidateCreditFlow liquidator poolAddr env req = ok (out, next)) :
    next.ctx = env.ctx ∧
    req.receiverId ≠ req.accountId ∧
    out.nextReceiver.spoke_id = req.account.spoke_id ∧
    out.nextAccount.owner = req.account.owner ∧
    out.nextAccount.spoke_id = req.account.spoke_id ∧
    (∀ k pos, (k, pos) ∈ (req.receiver.supply_positions : List _) →
      ∃ pos', (k, pos') ∈ (out.nextReceiver.supply_positions : List _) ∧
        pos'.liquidation_threshold = pos.liquidation_threshold ∧
        pos'.liquidation_bonus = pos.liquidation_bonus ∧
        pos'.loan_to_value = pos.loan_to_value ∧
        pos'.liquidation_fees = pos.liquidation_fees) ∧
    (∀ t ∈ out.splits, t.2.1 = t.2.2.1 + t.2.2.2 ∧ 0 ≤ t.2.2.1 ∧ 0 ≤ t.2.2.2) ∧
    (∀ k u0, k.asset < 2^64 →
      HostBridge.storageGet env .persistent spokeUsageCodec (req.account.spoke_id.val, k) = ok (some u0) →
      ∃ u1, HostBridge.storageGet next .persistent spokeUsageCodec (req.account.spoke_id.val, k) = ok (some u1) ∧
        u1.suppliedScaled.val = u0.suppliedScaled.val - creditFeeForKey out.splits k ∧
        u1.borrowedScaled = u0.borrowedScaled) ∧
    HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount) ∧
    HostBridge.storageGet next .persistent accountCodec req.receiverId = ok (some out.nextReceiver) ∧
    0 < out.transferAmount ∧
    (∀ slot, slot.durability ≠ .temporary →
      (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
      (∀ k, slot ≠ env.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (req.account.spoke_id.val, k))) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
      slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.receiverId) →
      next.state.store slot = env.state.store slot) := by
  unfold liquidateCreditFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  by_cases hSelf : req.receiverId = req.accountId
  · simp [hSelf, Result.fail_eq_vis] at hFlow
  · simp only [hSelf, ↓reduceIte] at hFlow
    by_cases hMis : req.receiver.spoke_id ≠ req.account.spoke_id
    · simp [hMis, Result.fail_eq_vis] at hFlow
    · simp only [hMis, ↓reduceIte] at hFlow
      cases hRA : req.receiverAuthorized with
      | false => simp [hRA, Result.fail_eq_vis] at hFlow
      | true =>
        simp only [hRA, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hFlow
        obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨scaled, hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨_, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨⟨_, _⟩, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨soc, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨nextAcc, hNextAcc, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨⟨nextRec, splits, e2⟩, hLoop, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e4, h4, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e5, h5, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e6, h6, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        simp only [ok.injEq, Prod.mk.injEq] at hRet; rcases hRet with ⟨rfl, rfl⟩
        have hSpokeEq : req.receiver.spoke_id = req.account.spoke_id := Classical.not_not.mp hMis
        obtain ⟨hOwnAcc, hSpokeAcc, _, _, _⟩ :=
          applyLiquidationToAccount_invariants req.account nextAcc plan'.repayment.repaid scaled soc hNextAcc
        have hSeizedAssetFit : ∀ s ∈ (scaled : List types.SeizeEntry), s.hub_asset.asset < 2^64 := fun s hs => by
          obtain ⟨x, hx, hHak⟩ := scale_seizures_to_received_hub_assets plan'.seized scaled
            req.receivedUsd plan'.repayment.repay_usd hScale s hs
          obtain ⟨pos, hLk, _, _⟩ :=
            (ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held ()
              req.account req.payments req.ctx ctx1 plan' hSupKeys hPlan).1 x hx
          have hMemSup : (x.hub_asset, pos) ∈ (req.account.supply_positions : List _) := by
            classical
            unfold ControllerAeneas.Proofs.mapLookup at hLk
            cases hF : (req.account.supply_positions : List _).find? (fun e => decide (e.1 = x.hub_asset)) with
            | none => rw [hF] at hLk; simp at hLk
            | some p =>
              rw [hF] at hLk; simp only [Option.map_some, Option.some.injEq] at hLk
              have hEqK : p.1 = x.hub_asset := by simpa using List.find?_some hF
              rw [← hEqK, ← hLk]; exact List.mem_of_find?_eq_some hF
          exact hHak ▸ hFitAcc.2.1 (x.hub_asset, pos) hMemSup
        obtain ⟨hCtx2, _, hRecSpoke, _, hRecFitFn, hRecStamps, _, hSplits, _, hStore2, hUsage2⟩ :=
          applyCreditSeizuresLoop_spec req.account.spoke_id req.listingCfgOf
            scaled hSeizedAssetFit req.receiver nextRec e1 e2 splits hLoop
        have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
        have hCtx3 := HostBridge.sacTransfer_preserves_ctx h3
        have hCtx4 := HostBridge.storageSet_preserves_ctx h4
        have hCtx5 := HostBridge.storageSet_preserves_ctx h5
        obtain ⟨hCtx6, hStore6⟩ := HostBridge.emitEvent_preserves_ctx_and_store h6
        have hAccRecSlotNe : e4.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) ≠
            e4.ctx.storage.slot .persistent (accountCodec.encodeKey req.receiverId) := fun hEq => by
          have hK := congrArg (·.key) hEq
          simp [Storage.Context.slot, accountCodec, StorageCodecs.taggedKey] at hK
          have hVal := congrArg BitVec.toNat hK
          simp only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hAccIdFit, Nat.mod_eq_of_lt hRecIdFit] at hVal
          exact hSelf hVal.symm
        have hGetAcc6 : HostBridge.storageGet e6 .persistent accountCodec req.accountId = ok (some nextAcc) := by
          rw [HostBridge.storageGet_after_emitEvent h6, HostBridge.storageGet_congr_slot (by rw [hCtx5])
            (HostBridge.storageSet_preserves_other_slots h5 _ hAccRecSlotNe),
            HostBridge.storageGet_after_set h4 (accountCodec_roundtrip_of_handlesFit
              (applyLiquidationToAccount_preserves_handlesFit hFitAcc hNextAcc))]
        have hGetRec6 : HostBridge.storageGet e6 .persistent accountCodec req.receiverId = ok (some nextRec) := by
          rw [HostBridge.storageGet_after_emitEvent h6,
            HostBridge.storageGet_after_set h5 (accountCodec_roundtrip_of_handlesFit (hRecFitFn hFitRec))]
        have hUsage6 : ∀ k u0, k.asset < 2^64 →
            HostBridge.storageGet env .persistent spokeUsageCodec (req.account.spoke_id.val, k) = ok (some u0) →
            ∃ u1, HostBridge.storageGet e6 .persistent spokeUsageCodec (req.account.spoke_id.val, k) = ok (some u1) ∧
              u1.suppliedScaled.val = u0.suppliedScaled.val - creditFeeForKey splits k ∧
              u1.borrowedScaled = u0.borrowedScaled := fun k u0 hkFit hu0 => by
          obtain ⟨u2, hu2, hSup2, hBor2⟩ := hUsage2 k u0 hkFit (by
            rwa [HostBridge.storageGet_congr_slot (by rw [hCtx1])
              (HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp [Storage.Context.slot]))])
          refine ⟨u2, ?_, hSup2, hBor2⟩
          rw [HostBridge.storageGet_after_emitEvent h6,
            storageGet_frame_of_storageSet (durR := .persistent) (codecR := spokeUsageCodec)
              (keyR := (req.account.spoke_id.val, k)) h5 (spokeUsageCodec_slot_ne_account_slot e4.ctx.storage _ _),
            storageGet_frame_of_storageSet (durR := .persistent) (codecR := spokeUsageCodec)
              (keyR := (req.account.spoke_id.val, k)) h4 (spokeUsageCodec_slot_ne_account_slot e3.ctx.storage _ _),
            storageGet_frame_of_sacTransfer (durR := .persistent) (codecR := spokeUsageCodec)
              (keyR := (req.account.spoke_id.val, k)) h3 (by decide)
              (fun owner => spokeUsageCodec_slot_ne_sac_slot e2.ctx.storage _ owner),
            hu2]
        refine ⟨by rw [hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1], hSelf, by rw [hRecSpoke, hSpokeEq],
          hOwnAcc, hSpokeAcc, hRecStamps, hSplits, hUsage6, hGetAcc6, hGetRec6,
          (deriveRepayTransferAmount_spec _ _ _ hAmt).2.2.2.1,
          fun slot hNT hNonSac hNonSpoke hNonAcc hNonRec => ?_⟩
        rw [hStore6,
          HostBridge.storageSet_preserves_other_slots h5 slot (by rw [hCtx4, hCtx3, hCtx2, hCtx1]; exact hNonRec),
          HostBridge.storageSet_preserves_other_slots h4 slot (by rw [hCtx3, hCtx2, hCtx1]; exact hNonAcc),
          HostBridge.sacTransfer_preserves_persistent_other_slots h3 slot hNT
            (fun owner => by rw [hCtx2, hCtx1]; exact hNonSac owner),
          hStore2 slot hNT (fun k => by rw [hCtx1]; exact hNonSpoke k),
          HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

structure FullCloseOfferRequest where
  accountId : Nat
  account : types.Account
  offers : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)
  debtKey : types.HubAssetKey
  debtScaledBefore : Std.I128
  borrowIndex : Std.I128
  assetDecimals : Std.U32
  receivedAmount : Int

structure FullCloseOfferOutput where
  offeredAmount : Int
  actualDebt : Int
  netRepay : Int
  excessRefund : Int
  debtBurned : Int
  debtScaledAfter : Int

noncomputable def liquidateFullCloseWithOfferFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : FullCloseOfferRequest) :
    Result (FullCloseOfferOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  let merged ← payment_legs.aggregate_positive_payments () req.offers
  match merged.find? (fun p => hubAssetKeyBEq p.1 req.debtKey) with
  | none => fail .assertionFailure
  | some (_, pull) =>
    if req.debtScaledBefore.val < 0 ∨ req.borrowIndex.val ≤ 0 ∨ req.assetDecimals.val > 18 then
      fail .assertionFailure
    else if req.receivedAmount ≤ 0 ∨ req.receivedAmount > pull.val then
      fail .assertionFailure
    else do
      let actualDebt := ControllerAeneas.Proofs.clD
        (req.debtScaledBefore.val * req.borrowIndex.val)
        (10^27 * 10^(27 - req.assetDecimals.val))
      let burn := computeDebtBurn req.debtScaledBefore.val req.borrowIndex.val
        req.assetDecimals.val req.receivedAmount
      let netRepay := if actualDebt ≤ req.receivedAmount then actualDebt else req.receivedAmount
      let excessRefund := req.receivedAmount - netRepay
      let e2 ← HostBridge.sacTransfer e1 liquidator poolAddr req.receivedAmount
      let e3 ←
        if excessRefund = 0 then ok e2
        else HostBridge.sacTransfer e2 poolAddr liquidator excessRefund
      ok ({ offeredAmount := pull.val, actualDebt, netRepay, excessRefund,
            debtBurned := burn, debtScaledAfter := req.debtScaledBefore.val - burn }, e3)

theorem fullCloseOfferFlow_invalid_offer_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : FullCloseOfferRequest)
    (hBad : (req.offers : List _) = [] ∨ ∃ p ∈ (req.offers : List _), p.2.val ≤ 0) :
    (HostBridge.runAtomic (liquidateFullCloseWithOfferFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateFullCloseWithOfferFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold liquidateFullCloseWithOfferFlow at hr
  obtain ⟨_, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨merged, hAgg, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  rcases hBad with hNil | hNonpos
  · exact ControllerAeneas.Proofs.aggregate_positive_payments_nil_fail () merged (hNil ▸ hAgg)
  · exact ControllerAeneas.Proofs.aggregate_positive_payments_nonpos_fail () req.offers hNonpos merged hAgg

theorem fullCloseOfferFlow_overpayment_refund_and_zero_debt
    (lId pId : Auth.ContractId)
    (env next : EnvState) (req : FullCloseOfferRequest) (out : FullCloseOfferOutput)
    (hNe : lId ≠ pId)
    (hFlow : liquidateFullCloseWithOfferFlow (.contract lId) (.contract pId) env req = ok (out, next))
    (hCovers : out.actualDebt ≤ req.receivedAmount) :
    next.ctx = env.ctx ∧
    out.netRepay = out.actualDebt ∧
    out.excessRefund = req.receivedAmount - out.actualDebt ∧
    out.netRepay + out.excessRefund = req.receivedAmount ∧
    0 ≤ out.excessRefund ∧
    out.debtBurned = req.debtScaledBefore.val ∧
    out.debtScaledAfter = 0 ∧
    SacConservation.sacBalOf env.ctx.contractId next.state.store lId =
      SacConservation.sacBalOf env.ctx.contractId env.state.store lId - out.actualDebt ∧
    SacConservation.sacBalOf env.ctx.contractId next.state.store pId =
      SacConservation.sacBalOf env.ctx.contractId env.state.store pId + out.actualDebt ∧
    SacConservation.sacBalOf env.ctx.contractId next.state.store lId +
      SacConservation.sacBalOf env.ctx.contractId next.state.store pId =
      SacConservation.sacBalOf env.ctx.contractId env.state.store lId +
      SacConservation.sacBalOf env.ctx.contractId env.state.store pId := by
  unfold liquidateFullCloseWithOfferFlow at hFlow
  obtain ⟨e1, h1, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨merged, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  cases hFind : merged.find? (fun p => hubAssetKeyBEq p.1 req.debtKey) with
  | none => simp [hFind, Result.fail_eq_vis] at hFlow
  | some p =>
    rcases p with ⟨pk, pull⟩; simp only [hFind] at hFlow
    by_cases hDom : req.debtScaledBefore.val < 0 ∨ req.borrowIndex.val ≤ 0 ∨ req.assetDecimals.val > 18
    · simp [hDom, Result.fail_eq_vis] at hFlow
    · simp only [hDom, ↓reduceIte] at hFlow
      by_cases hRcv : req.receivedAmount ≤ 0 ∨ req.receivedAmount > pull.val
      · simp [hRcv, Result.fail_eq_vis] at hFlow
      · simp only [hRcv, ↓reduceIte] at hFlow
        obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e3, h3, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        simp only [ok.injEq, Prod.mk.injEq] at hRet; rcases hRet with ⟨rfl, rfl⟩
        dsimp only at hCovers ⊢
        set actualDebt := ControllerAeneas.Proofs.clD (req.debtScaledBefore.val * req.borrowIndex.val)
          (10^27 * 10^(27 - req.assetDecimals.val))
        have hNetEq : (if actualDebt ≤ req.receivedAmount then actualDebt else req.receivedAmount) = actualDebt :=
          ite_eq_left hCovers
        have hBurnEq : computeDebtBurn req.debtScaledBefore.val req.borrowIndex.val
            req.assetDecimals.val req.receivedAmount = req.debtScaledBefore.val := by
          unfold computeDebtBurn; rw [ite_eq_right (by omega), ite_eq_left hCovers]
        have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
        have hCtx2 := HostBridge.sacTransfer_preserves_ctx h2
        obtain ⟨st2, hTr2, hSt2Eq⟩ := HostBridge.sacTransfer_elim h2
        have hEff2 := (SacConservation.stellarTransfer_contract_balance_effect hTr2).2.2 hNe
        rw [← congrArg (·.state.store) hSt2Eq] at hEff2
        have hBalL2 : SacConservation.sacBalOf env.ctx.contractId e2.state.store lId =
            SacConservation.sacBalOf env.ctx.contractId env.state.store lId - req.receivedAmount := by
          rw [← SacConservation.requireAuth_preserves_sacBal h1 env.ctx.contractId lId]
          simpa [hCtx1] using hEff2.1
        have hBalP2 : SacConservation.sacBalOf env.ctx.contractId e2.state.store pId =
            SacConservation.sacBalOf env.ctx.contractId env.state.store pId + req.receivedAmount := by
          rw [← SacConservation.requireAuth_preserves_sacBal h1 env.ctx.contractId pId]
          simpa [hCtx1] using hEff2.2.1
        have hExEq : req.receivedAmount -
            (if actualDebt ≤ req.receivedAmount then actualDebt else req.receivedAmount) =
            req.receivedAmount - actualDebt := by rw [hNetEq]
        have hCtx3AndBal : e3.ctx = env.ctx ∧
            SacConservation.sacBalOf env.ctx.contractId e3.state.store lId =
              SacConservation.sacBalOf env.ctx.contractId env.state.store lId - actualDebt ∧
            SacConservation.sacBalOf env.ctx.contractId e3.state.store pId =
              SacConservation.sacBalOf env.ctx.contractId env.state.store pId + actualDebt := by
          by_cases hEx0 : req.receivedAmount -
              (if actualDebt ≤ req.receivedAmount then actualDebt else req.receivedAmount) = 0
          · simp only [hEx0, ↓reduceIte, ok.injEq] at h3; subst h3
            have hRcvEq : req.receivedAmount = actualDebt := by rw [hExEq] at hEx0; omega
            exact ⟨hCtx2.trans hCtx1, by rw [hBalL2, hRcvEq], by rw [hBalP2, hRcvEq]⟩
          · simp only [hEx0, ↓reduceIte] at h3
            obtain ⟨st3, hTr3, hSt3Eq⟩ := HostBridge.sacTransfer_elim h3
            have hEff3 := (SacConservation.stellarTransfer_contract_balance_effect hTr3).2.2 hNe.symm
            rw [← congrArg (·.state.store) hSt3Eq] at hEff3
            refine ⟨(HostBridge.sacTransfer_preserves_ctx h3).trans (hCtx2.trans hCtx1), ?_, ?_⟩
            · have : SacConservation.sacBalOf env.ctx.contractId e3.state.store lId =
                  SacConservation.sacBalOf env.ctx.contractId e2.state.store lId + (req.receivedAmount - actualDebt) := by
                simpa [hCtx2, hCtx1, hExEq] using hEff3.2.1
              rw [this, hBalL2]; omega
            · have : SacConservation.sacBalOf env.ctx.contractId e3.state.store pId =
                  SacConservation.sacBalOf env.ctx.contractId e2.state.store pId - (req.receivedAmount - actualDebt) := by
                simpa [hCtx2, hCtx1, hExEq] using hEff3.1
              rw [this, hBalP2]; omega
        exact ⟨hCtx3AndBal.1, hNetEq, hExEq, by rw [hNetEq]; omega, by rw [hExEq]; omega,
          hBurnEq, by rw [hBurnEq]; omega, hCtx3AndBal.2.1, hCtx3AndBal.2.2,
          by rw [hCtx3AndBal.2.1, hCtx3AndBal.2.2]; omega⟩

end CreditAndFullClose

section BadDebtNftDelegates

def flashLoanFlagCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal HostError where
  encodeKey _ := StorageCodecs.taggedKey "FlashLoan" []
  encodeValue b := .bool b
  decodeValue | .bool b => .ok b | _ => .error HostError.unexpectedType

def nftControllerCodec : Storage.Codec Unit RuntimeVal Auth.ContractId RuntimeVal HostError where
  encodeKey _ := StorageCodecs.taggedKey "NftCtrl" []
  encodeValue c := .contractAddress c
  decodeValue | .contractAddress c => .ok c | _ => .error HostError.unexpectedType

def nftOwnerCodec : Storage.Codec Nat RuntimeVal Auth.ContractId RuntimeVal HostError where
  encodeKey tokenId := StorageCodecs.taggedKey "NftOwner" [.u64 (BitVec.ofNat 64 tokenId)]
  encodeValue owner := .contractAddress owner
  decodeValue | .contractAddress owner => .ok owner | _ => .error HostError.unexpectedType

def nftNextIdCodec : Storage.Codec Unit RuntimeVal Nat RuntimeVal HostError where
  encodeKey _ := StorageCodecs.taggedKey "NftNextId" []
  encodeValue n := .u64 (BitVec.ofNat 64 n)
  decodeValue | .u64 n => .ok n.toNat | _ => .error HostError.unexpectedType

def nftWasmCodec : Storage.Codec Unit RuntimeVal Nat RuntimeVal HostError where
  encodeKey _ := StorageCodecs.taggedKey "NftWasm" []
  encodeValue h := .u64 (BitVec.ofNat 64 h)
  decodeValue | .u64 h => .ok h.toNat | _ => .error HostError.unexpectedType

structure DelegateGrantVal where
  grantedBy : Auth.ContractId
  delegates : List Auth.ContractId
  deriving DecidableEq

def delegateCodec : Storage.Codec Nat RuntimeVal DelegateGrantVal RuntimeVal HostError where
  encodeKey accountId := StorageCodecs.taggedKey "Delegates" [.u64 (BitVec.ofNat 64 accountId)]
  encodeValue g := .vector [.contractAddress g.grantedBy, .vector (g.delegates.map .contractAddress)]
  decodeValue
    | .vector [.contractAddress gb, .vector ds] => do
      let dels ← ds.mapM fun | .contractAddress d => .ok d | _ => .error HostError.unexpectedType
      return { grantedBy := gb, delegates := dels }
    | _ => .error HostError.unexpectedType

theorem flashLoanFlagCodec_roundtrip (b : Bool) :
    flashLoanFlagCodec.decodeValue (flashLoanFlagCodec.encodeValue b) = .ok b := by cases b <;> rfl

theorem nftControllerCodec_roundtrip (c : Auth.ContractId) :
    nftControllerCodec.decodeValue (nftControllerCodec.encodeValue c) = .ok c := rfl

theorem nftOwnerCodec_roundtrip (owner : Auth.ContractId) :
    nftOwnerCodec.decodeValue (nftOwnerCodec.encodeValue owner) = .ok owner := rfl

theorem nftNextIdCodec_roundtrip (n : Nat) (hn : n < 2^64) :
    nftNextIdCodec.decodeValue (nftNextIdCodec.encodeValue n) = .ok n := by
  simp [nftNextIdCodec, BitVec.toNat_ofNat, Nat.mod_eq_of_lt (show n < 18446744073709551616 from hn)]

theorem nftWasmCodec_roundtrip (h : Nat) (hh : h < 2^64) :
    nftWasmCodec.decodeValue (nftWasmCodec.encodeValue h) = .ok h := by
  simp [nftWasmCodec, BitVec.toNat_ofNat, Nat.mod_eq_of_lt (show h < 18446744073709551616 from hh)]

theorem delegateCodec_roundtrip (g : DelegateGrantVal) :
    delegateCodec.decodeValue (delegateCodec.encodeValue g) = .ok g := by
  have hMap := except_mapM_roundtrip RuntimeVal.contractAddress
    (fun | .contractAddress d => Except.ok d | _ => Except.error HostError.unexpectedType)
    (fun _ => True) (fun _ _ => rfl) g.delegates (fun _ _ => trivial)
  rcases g with ⟨gb, ds⟩; simp only [delegateCodec] at hMap ⊢; rw [hMap]; rfl

theorem nftOwnerCodec_key_ne_accountCodec_key (tokenId accountId : Nat) :
    nftOwnerCodec.encodeKey tokenId ≠ accountCodec.encodeKey accountId :=
  StorageCodecs.tagged_ne_of_tag_ne _ _ (by decide)

theorem nftOwnerCodec_key_ne_delegateCodec_key (tokenId accountId : Nat) :
    nftOwnerCodec.encodeKey tokenId ≠ delegateCodec.encodeKey accountId :=
  StorageCodecs.tagged_ne_of_tag_ne _ _ (by decide)

theorem delegateCodec_key_ne_accountCodec_key (dId aId : Nat) :
    delegateCodec.encodeKey dId ≠ accountCodec.encodeKey aId :=
  StorageCodecs.tagged_ne_of_tag_ne _ _ (by decide)

def positionNftMint (caller : StellarAsset.Address) (env : EnvState)
    (recipient : Auth.ContractId) : Result (Nat × EnvState) := do
  let optCtrl ← HostBridge.storageGet env .persistent nftControllerCodec ()
  match optCtrl with
  | none => fail .panic
  | some ctrl =>
    if caller ≠ .contract ctrl then fail .panic
    else do
      let e1 ← HostBridge.requireAuth env (.contract ctrl)
      let optNext ← HostBridge.storageGet e1 .persistent nftNextIdCodec ()
      let tokenId := optNext.getD 1
      if tokenId = 0 ∨ tokenId + 1 ≥ 2^64 then fail .assertionFailure
      else do
        let e2 ← HostBridge.storageSet e1 .persistent nftOwnerCodec tokenId recipient
        let e3 ← HostBridge.storageSet e2 .persistent nftNextIdCodec () (tokenId + 1)
        ok (tokenId, e3)

def positionNftBurn (caller : StellarAsset.Address) (env : EnvState)
    (tokenId : Nat) : Result (Auth.ContractId × EnvState) := do
  let optCtrl ← HostBridge.storageGet env .persistent nftControllerCodec ()
  match optCtrl with
  | none => fail .panic
  | some ctrl =>
    if caller ≠ .contract ctrl then fail .panic
    else do
      let e1 ← HostBridge.requireAuth env (.contract ctrl)
      let optOwner ← HostBridge.storageGet e1 .persistent nftOwnerCodec tokenId
      match optOwner with
      | none => fail .panic
      | some owner =>
        let e2 ← HostBridge.storageRemove e1 .persistent nftOwnerCodec tokenId
        ok (owner, e2)

def positionNftUpgrade (caller : StellarAsset.Address) (env : EnvState)
    (newWasmHash : Nat) : Result EnvState := do
  let optCtrl ← HostBridge.storageGet env .persistent nftControllerCodec ()
  match optCtrl with
  | none => fail .panic
  | some ctrl =>
    if caller ≠ .contract ctrl then fail .panic
    else do
      let e1 ← HostBridge.requireAuth env (.contract ctrl)
      HostBridge.storageSet e1 .persistent nftWasmCodec () newWasmHash

def positionNftTransfer (fromId toId : Auth.ContractId) (env : EnvState)
    (tokenId : Nat) : Result EnvState := do
  let e1 ← HostBridge.requireAuth env (.contract fromId)
  let optOwner ← HostBridge.storageGet e1 .persistent nftOwnerCodec tokenId
  match optOwner with
  | none => fail .panic
  | some owner =>
    if owner ≠ fromId then fail .panic
    else HostBridge.storageSet e1 .persistent nftOwnerCodec tokenId toId

def controllerCleanupAccountAndBurnNft (controllerAddr : Auth.ContractId)
    (env : EnvState) (accountId : Nat) : Result EnvState := do
  let optAcc ← HostBridge.storageGet env .persistent accountCodec accountId
  match optAcc with
  | none => fail .panic
  | some acc =>
    if !(acc.supply_positions : List _).isEmpty ∨ !(acc.borrow_positions : List _).isEmpty then
      fail .assertionFailure
    else do
      let e1 ← HostBridge.storageRemove env .persistent accountCodec accountId
      let (_, e2) ← positionNftBurn (.contract controllerAddr) e1 accountId
      ok e2

theorem positionNftMint_non_controller_rolls_back (caller : StellarAsset.Address)
    (env : EnvState) (recipient ctrl : Auth.ContractId)
    (hCtrl : HostBridge.storageGet env .persistent nftControllerCodec () = ok (some ctrl))
    (hNonCtrl : caller ≠ .contract ctrl) :
    HostBridge.runAtomic (positionNftMint caller) env recipient = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; simp [positionNftMint, hCtrl, hNonCtrl]

theorem positionNftBurn_non_controller_rolls_back (caller : StellarAsset.Address)
    (env : EnvState) (tokenId : Nat) (ctrl : Auth.ContractId)
    (hCtrl : HostBridge.storageGet env .persistent nftControllerCodec () = ok (some ctrl))
    (hNonCtrl : caller ≠ .contract ctrl) :
    HostBridge.runAtomic (positionNftBurn caller) env tokenId = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; simp [positionNftBurn, hCtrl, hNonCtrl]

theorem positionNftUpgrade_non_controller_rolls_back (caller : StellarAsset.Address)
    (env : EnvState) (newWasmHash : Nat) (ctrl : Auth.ContractId)
    (hCtrl : HostBridge.storageGet env .persistent nftControllerCodec () = ok (some ctrl))
    (hNonCtrl : caller ≠ .contract ctrl) :
    HostBridge.runAtomic (fun e h => do let e' ← positionNftUpgrade caller e h; ok ((), e'))
      env newWasmHash = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [positionNftUpgrade, hCtrl, hNonCtrl, Result.fail_eq_vis]; congr 1; funext x; exact PEmpty.elim x

theorem controllerCleanupBurn_indebted_rolls_back (controllerAddr : Auth.ContractId)
    (env : EnvState) (accountId : Nat) (acc : types.Account)
    (hAcc : HostBridge.storageGet env .persistent accountCodec accountId = ok (some acc))
    (hIndebted : (acc.borrow_positions : List _) ≠ []) :
    HostBridge.runAtomic (fun e id => do let e' ← controllerCleanupAccountAndBurnNft controllerAddr e id; ok ((), e'))
      env accountId = (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  rcases hBp : (acc.borrow_positions : List _) with _ | _
  · exact absurd hBp hIndebted
  · simp [controllerCleanupAccountAndBurnNft, hAcc, hBp, Result.fail_eq_vis]; congr 1; funext x; exact PEmpty.elim x

/-- Controller account/NFT removal projection only. Production first calls
`pool_seize_positions` for every remaining supply and debt position and updates
spoke usage. This definition omits those writes, so its successful gate spec
alone does not establish pool accounting or complete cleanup correspondence. -/
def executeBadDebtCleanupHost (controllerAddr : Auth.ContractId) (env : EnvState)
    (accountId : Nat) (_acc : types.Account) (totals : risk.totals.AccountRiskTotals) :
    Result EnvState := do
  let e1 ← HostBridge.storageRemove env .persistent accountCodec accountId
  let (_, e2) ← positionNftBurn (.contract controllerAddr) e1 accountId
  HostBridge.emitEvent e2 [.symbol "clean_bad_debt".toUTF8]
    (.vector [.u64 (BitVec.ofNat 64 accountId), .int128 .signed totals.total_debt.bv,
      .int128 .signed totals.total_collateral.bv])

private theorem executeBadDebtCleanupHost_spec {controllerAddr : Auth.ContractId}
    {e1 e2 : EnvState} {accountId : Nat} {acc : types.Account}
    {totals : risk.totals.AccountRiskTotals}
    (hClean : executeBadDebtCleanupHost controllerAddr e1 accountId acc totals = ok e2) :
    HostBridge.storageGet e2 .persistent accountCodec accountId = ok none ∧
    HostBridge.storageGet e2 .persistent nftOwnerCodec accountId = ok none := by
  unfold executeBadDebtCleanupHost at hClean
  obtain ⟨eRemAcc, hRemAcc, hClean⟩ := ControllerAeneas.Proofs.pl_bind_ok hClean
  obtain ⟨⟨_, eBurn⟩, hBurn, hEmit⟩ := ControllerAeneas.Proofs.pl_bind_ok hClean
  unfold positionNftBurn at hBurn
  obtain ⟨optCtrl, _, hBurn⟩ := ControllerAeneas.Proofs.pl_bind_ok hBurn
  cases optCtrl with
  | none => simp [Result.fail_eq_vis] at hBurn
  | some ctrl =>
    by_cases hCtrlEq : (.contract controllerAddr : StellarAsset.Address) = .contract ctrl
    · simp only [hCtrlEq, ne_eq, not_true_eq_false, ↓reduceIte] at hBurn
      obtain ⟨eCtrlAuth, hCtrlAuth, hBurn⟩ := ControllerAeneas.Proofs.pl_bind_ok hBurn
      obtain ⟨optOwner, _, hBurn⟩ := ControllerAeneas.Proofs.pl_bind_ok hBurn
      cases optOwner with
      | none => simp [Result.fail_eq_vis] at hBurn
      | some _ =>
        obtain ⟨eRemNft, hRemNft, hBurnRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hBurn
        simp only [ok.injEq, Prod.mk.injEq] at hBurnRet; obtain ⟨_, rfl⟩ := hBurnRet
        refine ⟨?_, by rw [HostBridge.storageGet_after_emitEvent hEmit, HostBridge.storageGet_after_remove hRemNft]⟩
        rw [HostBridge.storageGet_after_emitEvent hEmit,
          storageGet_frame_of_storageRemove (durR := .persistent) (codecR := accountCodec) (keyR := accountId) hRemNft
            (fun hEq => (nftOwnerCodec_key_ne_accountCodec_key accountId accountId).symm (congrArg Storage.Slot.key hEq)),
          storageGet_frame_of_requireAuth (durR := .persistent) (codecR := accountCodec) (keyR := accountId) hCtrlAuth (by decide),
          HostBridge.storageGet_after_remove hRemAcc]
    · simp [hCtrlEq, Result.fail_eq_vis] at hBurn

structure BadDebtRequest where
  accountId : Nat
  ctx : context.Context

structure BadDebtOutput where
  totals : risk.totals.AccountRiskTotals
  socialized : Bool

noncomputable def cleanBadDebtFlow (caller : StellarAsset.Address) (controllerAddr : Auth.ContractId)
    (env : EnvState) (req : BadDebtRequest) : Result (BadDebtOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env caller
  let optFlash ← HostBridge.storageGet e1 .temporary flashLoanFlagCodec ()
  if optFlash = some true then fail .assertionFailure
  else do
    let optAcc ← HostBridge.storageGet e1 .persistent accountCodec req.accountId
    match optAcc with
    | none => fail .panic
    | some acc =>
      if (acc.borrow_positions : List _).isEmpty then fail .assertionFailure
      else do
        let (totals, _) ← risk.totals.calculate_account_risk_totals () req.ctx
          acc.supply_positions acc.borrow_positions
        let admits ← positions.liquidation.curve.is_socializable_bad_debt
          totals.total_debt totals.total_collateral
        if !admits then fail .assertionFailure
        else do
          let e2 ← executeBadDebtCleanupHost controllerAddr e1 req.accountId acc totals
          ok ({ totals, socialized := true }, e2)

noncomputable def forceSocializeBadDebtFlow (caller admin : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env : EnvState) (req : BadDebtRequest) :
    Result (BadDebtOutput × EnvState) := do
  if caller ≠ admin then fail .panic
  else do
    let e1 ← HostBridge.requireAuth env admin
    let optFlash ← HostBridge.storageGet e1 .temporary flashLoanFlagCodec ()
    if optFlash = some true then fail .assertionFailure
    else do
      let optAcc ← HostBridge.storageGet e1 .persistent accountCodec req.accountId
      match optAcc with
      | none => fail .panic
      | some acc =>
        if (acc.borrow_positions : List _).isEmpty then fail .assertionFailure
        else do
          let (totals, _) ← risk.totals.calculate_account_risk_totals () req.ctx
            acc.supply_positions acc.borrow_positions
          if totals.total_debt.val ≤ totals.total_collateral.val then fail .assertionFailure
          else do
            let e2 ← executeBadDebtCleanupHost controllerAddr e1 req.accountId acc totals
            ok ({ totals, socialized := true }, e2)

private theorem cleanBadDebtFlow_false_gate_rolls_back (caller : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env e1 : EnvState) (req : BadDebtRequest)
    (acc : types.Account) (totals : risk.totals.AccountRiskTotals) (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env caller = ok e1)
    (hNoFlash : HostBridge.storageGet e1 .temporary flashLoanFlagCodec () ≠ ok (some true))
    (hAcc : HostBridge.storageGet e1 .persistent accountCodec req.accountId = ok (some acc))
    (hTotals : risk.totals.calculate_account_risk_totals () req.ctx acc.supply_positions acc.borrow_positions = ok (totals, ctx1))
    (hIsSoc : positions.liquidation.curve.is_socializable_bad_debt totals.total_debt totals.total_collateral = ok false) :
    (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold cleanBadDebtFlow at hr; rw [hAuth, bind_ok] at hr
  obtain ⟨optFlash, hFl, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  have hFlNe : optFlash ≠ some true := fun hEq => hNoFlash (hFl.trans (by simp [hEq]))
  simp [hFlNe, hAcc, hTotals, hIsSoc, Result.fail_eq_vis] at hr

theorem cleanBadDebtFlow_solvent_rolls_back (caller : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env e1 : EnvState) (req : BadDebtRequest)
    (acc : types.Account) (totals : risk.totals.AccountRiskTotals) (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env caller = ok e1)
    (hNoFlash : HostBridge.storageGet e1 .temporary flashLoanFlagCodec () ≠ ok (some true))
    (hAcc : HostBridge.storageGet e1 .persistent accountCodec req.accountId = ok (some acc))
    (_hDebt : (acc.borrow_positions : List _) ≠ [])
    (hTotals : risk.totals.calculate_account_risk_totals () req.ctx acc.supply_positions acc.borrow_positions = ok (totals, ctx1))
    (hSolvent : totals.total_debt.val ≤ totals.total_collateral.val) :
    (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).1 ≠ ok v :=
  cleanBadDebtFlow_false_gate_rolls_back caller controllerAddr env e1 req acc totals ctx1 hAuth hNoFlash hAcc hTotals
    ((ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates totals.total_debt totals.total_collateral).1 hSolvent)

theorem cleanBadDebtFlow_above_dust_cap_rolls_back (caller : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env e1 : EnvState) (req : BadDebtRequest)
    (acc : types.Account) (totals : risk.totals.AccountRiskTotals) (ctx1 : context.Context)
    (hAuth : HostBridge.requireAuth env caller = ok e1)
    (hNoFlash : HostBridge.storageGet e1 .temporary flashLoanFlagCodec () ≠ ok (some true))
    (hAcc : HostBridge.storageGet e1 .persistent accountCodec req.accountId = ok (some acc))
    (_hDebt : (acc.borrow_positions : List _) ≠ [])
    (hTotals : risk.totals.calculate_account_risk_totals () req.ctx acc.supply_positions acc.borrow_positions = ok (totals, ctx1))
    (hAboveCap : 5 * 10^18 < totals.total_collateral.val) :
    (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).1 ≠ ok v :=
  cleanBadDebtFlow_false_gate_rolls_back caller controllerAddr env e1 req acc totals ctx1 hAuth hNoFlash hAcc hTotals
    ((ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates totals.total_debt totals.total_collateral).2.1 hAboveCap)

theorem cleanBadDebtFlow_spec (caller : StellarAsset.Address) (controllerAddr : Auth.ContractId)
    (env next : EnvState) (req : BadDebtRequest) (out : BadDebtOutput)
    (hFlow : cleanBadDebtFlow caller controllerAddr env req = ok (out, next)) :
    out.totals.total_collateral.val < out.totals.total_debt.val ∧
    out.totals.total_collateral.val ≤ 5 * 10^18 ∧
    HostBridge.storageGet next .persistent accountCodec req.accountId = ok none ∧
    HostBridge.storageGet next .persistent nftOwnerCodec req.accountId = ok none := by
  unfold cleanBadDebtFlow at hFlow
  obtain ⟨_, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  obtain ⟨optFlash, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
  by_cases hFl : optFlash = some true
  · simp [hFl, Result.fail_eq_vis] at hFlow
  · simp only [hFl, ↓reduceIte] at hFlow
    obtain ⟨optAcc, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
    cases optAcc with
    | none => simp [Result.fail_eq_vis] at hFlow
    | some acc =>
      simp only at hFlow
      by_cases hEmp : (acc.borrow_positions : List _).isEmpty = true
      · simp [hEmp, Result.fail_eq_vis] at hFlow
      · simp only [hEmp, Bool.false_eq_true, ↓reduceIte] at hFlow
        obtain ⟨⟨totals, _⟩, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨admits, hSoc, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        cases admits with
        | false => simp [Result.fail_eq_vis] at hFlow
        | true =>
          simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hFlow
          obtain ⟨e2, hClean, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
          simp only [ok.injEq, Prod.mk.injEq] at hRet; rcases hRet with ⟨rfl, rfl⟩
          have hGates := (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates
            totals.total_debt totals.total_collateral).2.2.mp hSoc
          exact ⟨hGates.1, hGates.2, executeBadDebtCleanupHost_spec hClean⟩

theorem forceSocializeBadDebtFlow_non_admin_rolls_back (caller admin : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env : EnvState) (req : BadDebtRequest)
    (hNonAdmin : caller ≠ admin) :
    HostBridge.runAtomic (forceSocializeBadDebtFlow caller admin controllerAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back; simp [forceSocializeBadDebtFlow, hNonAdmin]

theorem forceSocializeBadDebtFlow_solvent_rolls_back (caller admin : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env e1 : EnvState) (req : BadDebtRequest)
    (acc : types.Account) (totals : risk.totals.AccountRiskTotals) (ctx1 : context.Context)
    (hAdmin : caller = admin)
    (hAuth : HostBridge.requireAuth env admin = ok e1)
    (hNoFlash : HostBridge.storageGet e1 .temporary flashLoanFlagCodec () ≠ ok (some true))
    (hAcc : HostBridge.storageGet e1 .persistent accountCodec req.accountId = ok (some acc))
    (hDebt : (acc.borrow_positions : List _) ≠ [])
    (hTotals : risk.totals.calculate_account_risk_totals () req.ctx acc.supply_positions acc.borrow_positions = ok (totals, ctx1))
    (hSolvent : totals.total_debt.val ≤ totals.total_collateral.val) :
    (HostBridge.runAtomic (forceSocializeBadDebtFlow caller admin controllerAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (forceSocializeBadDebtFlow caller admin controllerAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back; intro _ hr; unfold forceSocializeBadDebtFlow at hr; subst hAdmin
  simp only [ne_eq, not_true_eq_false, ↓reduceIte, hAuth, bind_ok] at hr
  obtain ⟨optFlash, hFl, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  have hFlNe : optFlash ≠ some true := fun hEq => hNoFlash (hFl.trans (by simp [hEq]))
  have hNotEmp : (acc.borrow_positions : List _).isEmpty = false := by
    rcases hBp : (acc.borrow_positions : List _) with _ | _
    · exact absurd hBp hDebt
    · rfl
  simp only [hFlNe, hAcc, hNotEmp, hTotals, Bool.false_eq_true, ↓reduceIte, bind_ok] at hr
  simp [hSolvent, Result.fail_eq_vis] at hr

theorem forceSocializeBadDebtFlow_spec (caller admin : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env next : EnvState) (req : BadDebtRequest)
    (out : BadDebtOutput)
    (hFlow : forceSocializeBadDebtFlow caller admin controllerAddr env req = ok (out, next)) :
    caller = admin ∧
    out.totals.total_collateral.val < out.totals.total_debt.val ∧
    HostBridge.storageGet next .persistent accountCodec req.accountId = ok none ∧
    HostBridge.storageGet next .persistent nftOwnerCodec req.accountId = ok none := by
  unfold forceSocializeBadDebtFlow at hFlow
  by_cases hAd : caller = admin
  · subst hAd; simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hFlow
    obtain ⟨_, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
    obtain ⟨optFlash, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
    by_cases hFl : optFlash = some true
    · simp [hFl, Result.fail_eq_vis] at hFlow
    · simp only [hFl, ↓reduceIte] at hFlow
      obtain ⟨optAcc, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
      cases optAcc with
      | none => simp [Result.fail_eq_vis] at hFlow
      | some acc =>
        simp only at hFlow
        by_cases hEmp : (acc.borrow_positions : List _).isEmpty = true
        · simp [hEmp, Result.fail_eq_vis] at hFlow
        · simp only [hEmp, Bool.false_eq_true, ↓reduceIte] at hFlow
          obtain ⟨⟨totals, _⟩, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
          by_cases hSol : totals.total_debt.val ≤ totals.total_collateral.val
          · simp [hSol, Result.fail_eq_vis] at hFlow
          · simp [hSol] at hFlow
            obtain ⟨e2, hClean, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
            simp only [ok.injEq, Prod.mk.injEq] at hRet; rcases hRet with ⟨rfl, rfl⟩
            exact ⟨rfl, by simp only; omega, executeBadDebtCleanupHost_spec hClean⟩
  · simp [hAd, Result.fail_eq_vis] at hFlow

def getDelegates (env : EnvState) (accountId : Nat) (owner : Auth.ContractId) :
    Result (List Auth.ContractId) := do
  let optGrant ← HostBridge.storageGet env .persistent delegateCodec accountId
  match optGrant with
  | none => ok []
  | some grant => if grant.grantedBy = owner then ok grant.delegates else ok []

def isOwnerOrDelegate (env : EnvState) (accountId : Nat)
    (caller currentOwner : Auth.ContractId) (isActiveManager : Bool) : Result Bool := do
  if caller = currentOwner then ok true
  else if !isActiveManager then ok false
  else do let dels ← getDelegates env accountId currentOwner; ok (dels.contains caller)

def addDelegateFlow (caller : Auth.ContractId) (env : EnvState)
    (accountId : Nat) (delegate : Auth.ContractId) (isActiveManager : Bool) :
    Result EnvState := do
  let e1 ← HostBridge.requireAuth env (.contract caller)
  let optOwner ← HostBridge.storageGet e1 .persistent nftOwnerCodec accountId
  match optOwner with
  | none => fail .panic
  | some owner =>
    if owner ≠ caller then fail .panic
    else if !isActiveManager then fail .assertionFailure
    else do
      let dels ← getDelegates e1 accountId caller
      let nextDels := if dels.contains delegate then dels else dels ++ [delegate]
      HostBridge.storageSet e1 .persistent delegateCodec accountId
        { grantedBy := caller, delegates := nextDels }

def removeDelegateFlow (caller : Auth.ContractId) (env : EnvState)
    (accountId : Nat) (delegate : Auth.ContractId) : Result EnvState := do
  let e1 ← HostBridge.requireAuth env (.contract caller)
  let optOwner ← HostBridge.storageGet e1 .persistent nftOwnerCodec accountId
  match optOwner with
  | none => fail .panic
  | some owner =>
    if owner ≠ caller then fail .panic
    else do
      let optGrant ← HostBridge.storageGet e1 .persistent delegateCodec accountId
      match optGrant with
      | none => ok e1
      | some grant =>
        if grant.grantedBy ≠ caller then
          HostBridge.storageRemove e1 .persistent delegateCodec accountId
        else
          let nextDels := grant.delegates.filter (fun d => decide (d ≠ delegate))
          if nextDels.isEmpty then
            HostBridge.storageRemove e1 .persistent delegateCodec accountId
          else
            HostBridge.storageSet e1 .persistent delegateCodec accountId
              ({ grantedBy := caller, delegates := nextDels })

private theorem positionNftTransfer_spec {fromId toId : Auth.ContractId}
    {e1 e2 : EnvState} {tokenId : Nat}
    (hXfer : positionNftTransfer fromId toId e1 tokenId = ok e2) :
    HostBridge.storageGet e2 .persistent nftOwnerCodec tokenId = ok (some toId) ∧
    HostBridge.storageGet e2 .persistent delegateCodec tokenId =
      HostBridge.storageGet e1 .persistent delegateCodec tokenId := by
  unfold positionNftTransfer at hXfer
  obtain ⟨eX1, hXAuth, hXfer⟩ := ControllerAeneas.Proofs.pl_bind_ok hXfer
  obtain ⟨optOwn1, _, hXfer⟩ := ControllerAeneas.Proofs.pl_bind_ok hXfer
  cases optOwn1 with
  | none => simp [Result.fail_eq_vis] at hXfer
  | some own1 =>
    by_cases hOwn1Eq : own1 = fromId
    · subst hOwn1Eq; simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hXfer
      refine ⟨HostBridge.storageGet_after_set hXfer (nftOwnerCodec_roundtrip _), ?_⟩
      rw [storageGet_frame_of_storageSet (durR := .persistent) (codecR := delegateCodec) (keyR := tokenId) hXfer
          (fun hEq => (nftOwnerCodec_key_ne_delegateCodec_key tokenId tokenId).symm (congrArg Storage.Slot.key hEq)),
        storageGet_frame_of_requireAuth (durR := .persistent) (codecR := delegateCodec) (keyR := tokenId) hXAuth (by decide)]
    · simp [hOwn1Eq, Result.fail_eq_vis] at hXfer

theorem nft_transfer_invalidates_prior_owner_delegates
    (ownerA ownerB delegateD : Auth.ContractId) (accountId : Nat)
    (env0 env1 env2 : EnvState) (hNe : ownerA ≠ ownerB)
    (hAdd : addDelegateFlow ownerA env0 accountId delegateD true = ok env1)
    (hXfer : positionNftTransfer ownerA ownerB env1 accountId = ok env2) :
    HostBridge.storageGet env2 .persistent nftOwnerCodec accountId = ok (some ownerB) ∧
    getDelegates env2 accountId ownerB = ok [] ∧
    (delegateD ≠ ownerB → isOwnerOrDelegate env2 accountId delegateD ownerB true = ok false) ∧
    isOwnerOrDelegate env2 accountId ownerA ownerB true = ok false := by
  unfold addDelegateFlow at hAdd
  obtain ⟨_, _, hAdd⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
  obtain ⟨optOwner, _, hAdd⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
  cases optOwner with
  | none => simp [Result.fail_eq_vis] at hAdd
  | some own0 =>
    by_cases hOwnEq : own0 = ownerA
    · subst hOwnEq; simp only [ne_eq, not_true_eq_false, ↓reduceIte, Bool.not_true, Bool.false_eq_true] at hAdd
      obtain ⟨dels, _, hSetDel⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
      obtain ⟨hOwn2, hDelEq⟩ := positionNftTransfer_spec hXfer
      rw [HostBridge.storageGet_after_set hSetDel (delegateCodec_roundtrip _)] at hDelEq
      have hGetDels : getDelegates env2 accountId ownerB = ok [] := by simp [getDelegates, hDelEq, hNe]
      exact ⟨hOwn2, hGetDels, fun hDNe => by simp [isOwnerOrDelegate, hDNe, hGetDels],
        by simp [isOwnerOrDelegate, hNe, hGetDels]⟩
    · simp [hOwnEq, Result.fail_eq_vis] at hAdd

theorem inactive_manager_rejected_even_if_delegated (env : EnvState)
    (accountId : Nat) (caller owner : Auth.ContractId) (hNe : caller ≠ owner) :
    isOwnerOrDelegate env accountId caller owner false = ok false := by
  simp [isOwnerOrDelegate, hNe]

theorem removeDelegate_clears_stale_grant_prevents_reactivation
    (ownerA ownerB delegateD : Auth.ContractId) (accountId : Nat)
    (env0 env1 env2 : EnvState) (dels : List Auth.ContractId) (hNe : ownerA ≠ ownerB)
    (hDel : HostBridge.storageGet env0 .persistent delegateCodec accountId =
      ok (some { grantedBy := ownerA, delegates := [delegateD] }))
    (hOwnB : HostBridge.storageGet env0 .persistent nftOwnerCodec accountId = ok (some ownerB))
    (hRem : removeDelegateFlow ownerB env0 accountId delegateD = ok env1)
    (hBack : positionNftTransfer ownerB ownerA env1 accountId = ok env2)
    (hGet : getDelegates env2 accountId ownerA = ok dels) :
    HostBridge.storageGet env1 .persistent delegateCodec accountId = ok none ∧
    dels = [] := by
  unfold removeDelegateFlow at hRem
  obtain ⟨e1, hAuth, hRem⟩ := ControllerAeneas.Proofs.pl_bind_ok hRem
  obtain ⟨optOwn, hGetOwn, hRem⟩ := ControllerAeneas.Proofs.pl_bind_ok hRem
  have hCtx1 := HostBridge.requireAuth_preserves_ctx hAuth
  rw [HostBridge.storageGet_congr_slot (by rw [hCtx1])
    (HostBridge.requireAuth_preserves_non_temp_slots hAuth _ (by simp [Storage.Context.slot])),
    hOwnB, ok.injEq] at hGetOwn
  subst optOwn; simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hRem
  obtain ⟨optGrant, hGetGr, hRem⟩ := ControllerAeneas.Proofs.pl_bind_ok hRem
  rw [HostBridge.storageGet_congr_slot (by rw [hCtx1])
    (HostBridge.requireAuth_preserves_non_temp_slots hAuth _ (by simp [Storage.Context.slot])),
    hDel, ok.injEq] at hGetGr
  subst optGrant; simp only [hNe, not_false_eq_true, ↓reduceIte] at hRem
  have hDel1 := HostBridge.storageGet_after_remove hRem
  obtain ⟨_, hDel2⟩ := positionNftTransfer_spec hBack
  rw [hDel1] at hDel2; simp [getDelegates, hDel2] at hGet
  exact ⟨hDel1, hGet⟩

end BadDebtNftDelegates

section ExtendedNonVacuity

private def wSacId : Auth.ContractId := 99#256
private def wLId : Auth.ContractId := 1#256
private def wPId : Auth.ContractId := 2#256
private def wCtrlId : Auth.ContractId := 10#256
private def wOwnerA : Auth.ContractId := 1#256
private def wOwnerB : Auth.ContractId := 2#256
private def wDelegateD : Auth.ContractId := 3#256

private def wStorageCtx : LedgerState.StorageContext :=
  { currentContract := wSacId, footprint := fun _ => some .readWrite,
    temporaryMinLiveUntil := 0, persistentMinLiveUntil := 0 }

private def wTtlCtx : ContractTtl.Context :=
  { currentContract := (), footprint := fun _ => some .readWrite,
    temporaryMinLiveUntil := 0, persistentMinLiveUntil := 0 }

private def wCtx : LedgerState.Context :=
  { storage := wStorageCtx, time := { sequence := 10, maxLiveUntil := 6311999 },
    source := 0#256, ttlContext := wTtlCtx }

private def wInitTtl : ContractTtl.State := fun slot =>
  if slot = wTtlCtx.slot .persistent (.instance wSacId) then
    some ⟨.instance .stellarAsset, some 1000000⟩
  else none

private def wPoolTracker : InvokerAuth.Tracker :=
  { grantor := wPId,
    invocation := { root := ⟨⟨wSacId, "transfer", []⟩, []⟩, consumed := [],
                    frames := [⟨⟨wSacId, "transfer", []⟩, none⟩] } }

private def wInitAuth : SourceAccountAuth.State :=
  { source := 0#256, frames := [⟨wSacId, "transfer", []⟩, ⟨wLId, "liquidate", []⟩],
    trackers := [], invokerTrackers := [wPoolTracker] }

private def wBaseStore : LedgerState.Store := fun slot =>
  if slot = wStorageCtx.slot .instance SacMetadata.assetKey then
    some ⟨SacMetadata.encodeAsset .native, none⟩
  else if slot = wStorageCtx.slot .instance SacMetadata.metadataKey then
    some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
  else if slot = wStorageCtx.slot .persistent (SacContractBalance.key wLId) then
    some ⟨SacContractBalance.encode ⟨2000, true, false⟩, some 1000000⟩
  else if slot = wStorageCtx.slot .persistent (SacContractBalance.key wPId) then
    some ⟨SacContractBalance.encode ⟨500, true, false⟩, some 1000000⟩
  else if slot = wStorageCtx.slot .persistent (nftControllerCodec.encodeKey ()) then
    some ⟨nftControllerCodec.encodeValue wCtrlId, some 1000000⟩
  else none

private def wBaseEnv : EnvState :=
  { ctx := wCtx, state := { store := wBaseStore, auth := wInitAuth, contractTtl := wInitTtl, events := #[] } }

private theorem wCtx_permissive : ConcreteWitness.PermissiveCtx wCtx wSacId 1000000 :=
  ⟨rfl, fun _ => rfl, fun _ => rfl, by decide⟩

private theorem wBase_wf :
    ConcreteWitness.WellFormedSacToken wSacId [wLId, wPId] 1000000 wBaseEnv.state
      (fun id => if id = wLId then 2000 else 500) := by
  have hNeLP : wLId ≠ wPId := by decide
  have hMetaNeAsset : SacMetadata.metadataKey ≠ SacMetadata.assetKey := by
    simp [SacMetadata.metadataKey, SacMetadata.assetKey, SacMetadata.symbolValue]
  have hBalNe : SacContractBalance.key wPId ≠ SacContractBalance.key wLId := fun h =>
    SacConservation.sacSlot_ne_of_ne hNeLP.symm wStorageCtx (by simp [Storage.Context.slot, h])
  refine ⟨rfl, by simp [wBaseEnv, wInitTtl, wTtlCtx, ContractTtl.slot],
    fun cid ref => by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot,
      SacMetadata.assetKey, SacMetadata.metadataKey, SacContractBalance.key, nftControllerCodec, StorageCodecs.taggedKey],
    fun ref => by simp [wBaseEnv, wInitTtl, wTtlCtx, ContractTtl.slot],
    by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot],
    by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot, hMetaNeAsset],
    fun owner hMem => ?_⟩
  rcases List.mem_cons.mp hMem with rfl | hMem2
  · exact ⟨by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot], by simp [SacContractBalance.Fits]⟩
  · have hOw : owner = wPId := by simpa using hMem2
    subst hOw
    exact ⟨by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot, hBalNe, hNeLP.symm],
      by rw [ite_eq_right hNeLP.symm]; simp [SacContractBalance.Fits]⟩

private theorem storageSet_exists {Key Value DecodeError : Type}
    (env : EnvState) (durability : Storage.Durability)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError)
    (key : Key) (value : Value)
    (hPerm : ∀ slot, env.ctx.storage.footprint slot = some .readWrite) :
    ∃ next, HostBridge.storageSet env durability codec key value = ok next ∧
      next.ctx = env.ctx ∧ next.state.auth = env.state.auth ∧
      next.state.signedAuthorization = env.state.signedAuthorization := by
  have h := ConcreteWitness.storageSet_ok env durability codec key value hPerm
  exact ⟨_, h.1, rfl, rfl, rfl⟩

private theorem storageRemove_exists {Key Value DecodeError : Type}
    (env : EnvState) (durability : Storage.Durability)
    (codec : Storage.Codec Key RuntimeVal Value RuntimeVal DecodeError) (key : Key)
    (hPerm : env.ctx.storage.footprint (env.ctx.storage.slot durability (codec.encodeKey key)) = some .readWrite) :
    ∃ next, HostBridge.storageRemove env durability codec key = ok next ∧
      next.ctx = env.ctx ∧ next.state.auth = env.state.auth ∧
      next.state.signedAuthorization = env.state.signedAuthorization := by
  let slot := env.ctx.storage.slot durability (codec.encodeKey key)
  have hPermRaw : env.ctx.storage.footprint
      { contract := env.ctx.storage.currentContract, durability := durability, key := codec.encodeKey key } =
      some Storage.Access.readWrite := hPerm
  have hDel : Storage.delContractData env.ctx.storage env.state.store durability (codec.encodeKey key) =
      Except.ok (Storage.updateSlot env.state.store slot none) := by
    simp [Storage.delContractData, Storage.enforce, Storage.Access.permits, hPermRaw,
      slot, Storage.Context.slot, Bind.bind, Except.bind, Pure.pure, Except.pure]
  exact ⟨{ env with state := { env.state with store := Storage.updateSlot env.state.store slot none } },
    by simp [HostBridge.storageRemove, HostBridge.liftStorageError, HostBridge.liftHost,
      Storage.remove, hDel, Except.mapError, Except.map], rfl, rfl, rfl⟩

private theorem wBase_get_ctrl (auth' : SourceAccountAuth.State) :
    HostBridge.storageGet { wBaseEnv with state := { wBaseEnv.state with auth := auth' } }
      .persistent nftControllerCodec () = ok (some wCtrlId) := by
  have hk3 := StorageCodecs.tagged_ne_sacBalanceKey "NftCtrl" [] wLId (by decide)
  have hk4 := StorageCodecs.tagged_ne_sacBalanceKey "NftCtrl" [] wPId (by decide)
  simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
    Storage.getContractData, Storage.enforce, Storage.Access.permits, Storage.Context.slot,
    Storage.valueAt, wBaseEnv, wBaseStore, wCtx, wStorageCtx, Except.mapError, Except.map,
    nftControllerCodec, hk3, hk4]

theorem negative_zero_min_overflow_host_nonvacuous :
    let baseAcct := ControllerAeneas.Proofs.exAcc
    let baseCtx := ControllerAeneas.Proofs.exCtx
    let kKey := ControllerAeneas.Proofs.exKey
    let mkPlanReq := fun pmts =>
      ({ accountId := 7, account := baseAcct, payments := pmts,
         ctx := baseCtx, repayAsset := kKey.asset } : LiquidationPlanRequest)
    let mkExecReq := fun pmts =>
      ({ accountId := 7, account := baseAcct, payments := pmts,
         ctx := baseCtx, repayAsset := kKey.asset, receivedUsd := 100#i128 } : LiquidationExecutionRequest)
    let minI128 : Std.I128 := (-170141183460469231731687303715884105728)#i128
    let maxI128 : Std.I128 := 170141183460469231731687303715884105727#i128
    (∀ pmts ∈ [([], "empty"), ([(kKey, (-1)#i128)], "neg"),
               ([(kKey, 0#i128)], "zero"), ([(kKey, minI128)], "min"),
               ([(kKey, maxI128), (kKey, 1#i128)], "overflow")],
      (HostBridge.runAtomic (liquidatePlanFlow (.contract wLId) (.contract wPId))
        wBaseEnv (mkPlanReq pmts.1)).2 = wBaseEnv ∧
      (∀ v, (HostBridge.runAtomic (liquidatePlanFlow (.contract wLId) (.contract wPId))
        wBaseEnv (mkPlanReq pmts.1)).1 ≠ ok v) ∧
      (HostBridge.runAtomic (liquidateExecutionFlow (.contract wLId) (.contract wPId))
        wBaseEnv (mkExecReq pmts.1)).2 = wBaseEnv ∧
      (∀ v, (HostBridge.runAtomic (liquidateExecutionFlow (.contract wLId) (.contract wPId))
        wBaseEnv (mkExecReq pmts.1)).1 ≠ ok v)) := by
  intro baseAcct baseCtx kKey mkPlanReq mkExecReq minI128 maxI128 pmts hMem
  have hBoth : ∀ ps (hB : ps = [] ∨ ∃ p ∈ ps, p.2.val ≤ 0),
      (HostBridge.runAtomic (liquidatePlanFlow (.contract wLId) (.contract wPId)) wBaseEnv (mkPlanReq ps)).2 = wBaseEnv ∧
      (∀ v, (HostBridge.runAtomic (liquidatePlanFlow (.contract wLId) (.contract wPId)) wBaseEnv (mkPlanReq ps)).1 ≠ ok v) ∧
      (HostBridge.runAtomic (liquidateExecutionFlow (.contract wLId) (.contract wPId)) wBaseEnv (mkExecReq ps)).2 = wBaseEnv ∧
      (∀ v, (HostBridge.runAtomic (liquidateExecutionFlow (.contract wLId) (.contract wPId)) wBaseEnv (mkExecReq ps)).1 ≠ ok v) :=
    fun ps hB =>
      let p1 := liquidatePlanFlow_empty_or_nonpos_rolls_back (.contract wLId) (.contract wPId) wBaseEnv (mkPlanReq ps) hB
      let p2 := liquidateExecutionFlow_empty_or_nonpos_rolls_back (.contract wLId) (.contract wPId) wBaseEnv (mkExecReq ps) hB
      ⟨p1.1, p1.2, p2.1, p2.2⟩
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hMem
  rcases hMem with rfl | rfl | rfl | rfl | rfl
  · exact hBoth [] (Or.inl rfl)
  · exact hBoth _ (Or.inr ⟨(kKey, (-1)#i128), List.mem_cons_self, by decide⟩)
  · exact hBoth _ (Or.inr ⟨(kKey, 0#i128), List.mem_cons_self, by decide⟩)
  · exact hBoth _ (Or.inr ⟨(kKey, minI128), List.mem_cons_self, by decide⟩)
  · have hOvf : ∃ k, ControllerAeneas.Proofs.keyPaymentSum [(kKey, maxI128), (kKey, 1#i128)] k ≥ 2^127 := by
      refine ⟨kKey, ?_⟩
      rw [ControllerAeneas.Proofs.keyPaymentSum_cons, ControllerAeneas.Proofs.keyPaymentSum_cons]
      simp [ControllerAeneas.Proofs.keyPaymentSum,
        show maxI128.val = 170141183460469231731687303715884105727 from rfl,
        show (1#i128 : Std.I128).val = 1 from rfl]
    have p1 := liquidatePlanFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv (mkPlanReq _) hOvf
    have p2 := liquidateExecutionFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv (mkExecReq _) hOvf
    exact ⟨p1.1, p1.2, p2.1, p2.2⟩

theorem credit_mode_host_nonvacuous :
    let recPos : types.AccountPositionRaw :=
      { scaled_amount := 500#i128, liquidation_threshold := 8500#u32,
        liquidation_bonus := 600#u32, loan_to_value := 8000#u32, liquidation_fees := 1200#u32 }
    let recAcc : types.Account :=
      { owner := 2, spoke_id := 1#u32,
        supply_positions := [(ControllerAeneas.Proofs.exKey, recPos)], borrow_positions := [] }
    let cfg : types.AssetConfig :=
      { loan_to_value := 7500#i128, liquidation_threshold := 8000#i128,
        liquidation_bonus := 500#i128, liquidation_fees := 1000#i128,
        is_collateralizable := true, is_borrowable := true }
    let entry : types.SeizeEntry :=
      { hub_asset := ControllerAeneas.Proofs.exKey, amount := 1000#i128, protocol_fee := 10#i128,
        scaled_amount := 1000#i128, bonus_scaled := 100#i128, liquidation_fees := 1000#u32,
        feed := ControllerAeneas.Proofs.exFeed, market_index := ControllerAeneas.Proofs.exIndex }
    let uInit : SpokeUsageState := { suppliedScaled := 10000#i128, borrowedScaled := 500#i128 }
    (∃ splits nextRec e1 e2,
      HostBridge.storageSet wBaseEnv .persistent spokeUsageCodec (1, ControllerAeneas.Proofs.exKey)
        uInit = ok e1 ∧
      applyCreditSeizuresLoop 1#u32 (fun _ => cfg) [entry] recAcc e1 = ok (nextRec, splits, e2) ∧
      splits = [(ControllerAeneas.Proofs.exKey, 1000, 990, 10)] ∧
      nextRec.supply_positions =
        [(ControllerAeneas.Proofs.exKey, { recPos with scaled_amount := 1490#i128 })] ∧
      HostBridge.storageGet e2 .persistent spokeUsageCodec (1, ControllerAeneas.Proofs.exKey) =
        ok (some { suppliedScaled := 9990#i128, borrowedScaled := 500#i128 })) ∧
    ((HostBridge.runAtomic (liquidateCreditFlow (.contract wLId) (.contract wPId)) wBaseEnv
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
        ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 100#i128, receiverId := 7, receiver := recAcc,
        receiverAuthorized := true, listingCfgOf := fun _ => cfg }).2 = wBaseEnv ∧
     ∀ v, (HostBridge.runAtomic (liquidateCreditFlow (.contract wLId) (.contract wPId)) wBaseEnv
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
        ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 100#i128, receiverId := 7, receiver := recAcc,
        receiverAuthorized := true, listingCfgOf := fun _ => cfg }).1 ≠ ok v) ∧
    ((HostBridge.runAtomic (liquidateCreditFlow (.contract wLId) (.contract wPId)) wBaseEnv
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
        ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 100#i128, receiverId := 8,
        receiver := { recAcc with spoke_id := 2#u32 },
        receiverAuthorized := true, listingCfgOf := fun _ => cfg }).2 = wBaseEnv ∧
     ∀ v, (HostBridge.runAtomic (liquidateCreditFlow (.contract wLId) (.contract wPId)) wBaseEnv
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
        ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
        receivedUsd := 100#i128, receiverId := 8,
        receiver := { recAcc with spoke_id := 2#u32 },
        receiverAuthorized := true, listingCfgOf := fun _ => cfg }).1 ≠ ok v) := by
  intro recPos recAcc cfg entry uInit
  obtain ⟨e1, hSet, hCtx1, _, _⟩ := storageSet_exists wBaseEnv .persistent spokeUsageCodec
    (1, ControllerAeneas.Proofs.exKey) uInit (fun _ => rfl)
  obtain ⟨⟨feeR, liqR⟩, hSplitRaw0, hCeil, hSum, _, _, _, _⟩ :=
    ControllerAeneas.Proofs.spec_imp_eq_ok
      (ControllerAeneas.Proofs.split_seized_shares_spec () 1000#i128 100#i128 1000#u32
        (by decide) (by decide) (by decide))
  have hCeil10 : FixedPoint.Spec.IsCeil (100 * 1000) (10^4) 10 := by
    unfold FixedPoint.Spec.IsCeil; rw [ite_eq_left (by norm_num)]; norm_num
  have hFeeVal : feeR.val = 10 := FixedPoint.Spec.IsCeil.unique (by norm_num) (by simpa using hCeil) hCeil10
  have hLiqVal : liqR.val = 990 := by
    have hS1 : feeR.val + liqR.val = 1000 := by simpa using hSum
    omega
  have hFeeEq : feeR = 10#i128 := IScalar.eq_of_val_eq hFeeVal
  have hLiqEq : liqR = 990#i128 := IScalar.eq_of_val_eq hLiqVal
  rw [hFeeEq, hLiqEq] at hSplitRaw0
  have hCreditSup : creditReceiverSupplyEntry recAcc.supply_positions
      ControllerAeneas.Proofs.exKey 990 cfg =
      ok [(ControllerAeneas.Proofs.exKey, { recPos with scaled_amount := 1490#i128 })] := by
    simp [creditReceiverSupplyEntry, recAcc, recPos, List.find?, creditExistingSup,
      (by decide : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true),
      ResultLemmas.tryMkOpt_i128_eq (v := 1490) (c := 1490#i128) (by norm_num)]
  obtain ⟨e2, hSet2, _, _, _⟩ := storageSet_exists e1 .persistent spokeUsageCodec
    (1, ControllerAeneas.Proofs.exKey) { suppliedScaled := 9990#i128, borrowedScaled := 500#i128 }
    (fun slot => by rw [hCtx1]; rfl)
  exact ⟨⟨[(ControllerAeneas.Proofs.exKey, 1000, 990, 10)],
    { recAcc with supply_positions := [(ControllerAeneas.Proofs.exKey, { recPos with scaled_amount := 1490#i128 })] },
    e1, e2, hSet,
    by simp [applyCreditSeizuresLoop, creditSplitForEntry, entry, hSplitRaw0,
         show (1000#i128 : Std.I128).val = 1000 from rfl, hCreditSup,
         HostBridge.storageGet_after_set hSet (spokeUsageCodec_roundtrip _),
         ResultLemmas.tryMkOpt_i128_eq (v := 9990) (c := 9990#i128) (by norm_num), uInit, hSet2],
    rfl, rfl, HostBridge.storageGet_after_set hSet2 (spokeUsageCodec_roundtrip _)⟩,
    liquidateCreditFlow_self_credit_rolls_back (.contract wLId) (.contract wPId) wBaseEnv _ rfl,
    liquidateCreditFlow_spoke_mismatch_rolls_back (.contract wLId) (.contract wPId) wBaseEnv _ (by decide)⟩

private theorem wAgg_two_same :
    payment_legs.aggregate_positive_payments ()
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] =
      ok [(ControllerAeneas.Proofs.exKey, 1500#i128)] := by
  have hv1 : payment_legs.aggregate_payment_amount () none 1000#i128 = ok 1000#i128 := by
    simp [payment_legs.aggregate_payment_amount, validation.require_positive_amount, massert,
      lift, core.option.Option.unwrap_or, core.option.Option.unwrap_or_else,
      ResultLemmas.i128_checked_add_some 0#i128 1000#i128 1000#i128 rfl]
  have hv2 : payment_legs.aggregate_payment_amount () (some 1000#i128) 500#i128 = ok 1500#i128 := by
    simp [payment_legs.aggregate_payment_amount, validation.require_positive_amount, massert,
      lift, core.option.Option.unwrap_or, core.option.Option.unwrap_or_else,
      ResultLemmas.i128_checked_add_some 1000#i128 500#i128 1500#i128 rfl]
  have hEta : types.HubAssetKey.mk ControllerAeneas.Proofs.exKey.hub_id
      ControllerAeneas.Proofs.exKey.asset = ControllerAeneas.Proofs.exKey := rfl
  have hB1 : payment_legs.aggregate_positive_payments_loop0.body ()
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] [] [] =
      ok (.cont ([(ControllerAeneas.Proofs.exKey, 500#i128)],
        [ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1000#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift, aeneas_soroban_shim.Map.get, SorobanLeanAeneas.SdkModels.Map.get, hv1,
      aeneas_soroban_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, aeneas_soroban_shim.Map.set, hEta]
  have hB2 : payment_legs.aggregate_positive_payments_loop0.body ()
      [(ControllerAeneas.Proofs.exKey, 500#i128)]
      [ControllerAeneas.Proofs.exKey] [(ControllerAeneas.Proofs.exKey, 1000#i128)] =
      ok (.cont ([], [ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift, aeneas_soroban_shim.Map.get, SorobanLeanAeneas.SdkModels.Map.get, hEta, hv2, aeneas_soroban_shim.Map.set]
  have hB3 : payment_legs.aggregate_positive_payments_loop0.body ()
      [] [ControllerAeneas.Proofs.exKey] [(ControllerAeneas.Proofs.exKey, 1500#i128)] =
      ok (.done ([ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
  have hStep0 : payment_legs.aggregate_positive_payments_loop0
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] () [] [] =
      ok ([ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1500#i128)]) := by
    unfold payment_legs.aggregate_positive_payments_loop0
    rw [loop]; dsimp only; simp only [hB1, bind_ok]
    rw [loop]; dsimp only; simp only [hB2, bind_ok]
    rw [loop]; dsimp only; simp only [hB3, bind_ok]
  have hBL1a : payment_legs.aggregate_positive_payments_loop1.body ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [ControllerAeneas.Proofs.exKey] [] =
      ok (.cont ([], [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift, aeneas_soroban_shim.Map.get, SorobanLeanAeneas.SdkModels.Map.get, hEta,
      validation.expect_invariant, core.option.Option.unwrap_or_else, aeneas_soroban_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back]
  have hBL1b : payment_legs.aggregate_positive_payments_loop1.body ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [] [(ControllerAeneas.Proofs.exKey, 1500#i128)] =
      ok (.done [(ControllerAeneas.Proofs.exKey, 1500#i128)]) := by
    simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
  have hLoop1 : payment_legs.aggregate_positive_payments_loop1 [ControllerAeneas.Proofs.exKey] ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [] = ok [(ControllerAeneas.Proofs.exKey, 1500#i128)] := by
    unfold payment_legs.aggregate_positive_payments_loop1
    rw [loop]; dsimp only; simp only [hBL1a, bind_ok]
    rw [loop]; dsimp only; simp only [hBL1b, bind_ok]
  unfold payment_legs.aggregate_positive_payments
  simp [validation.require_non_empty_payments, aeneas_soroban_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, massert,
    aeneas_soroban_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, aeneas_soroban_shim.Map.new, SorobanLeanAeneas.SdkModels.Map.new,
    ControllerShared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter,
    aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter]
  rw [hStep0, bind_ok]; exact hLoop1

theorem full_close_overpayment_host_nonvacuous :
    let req : FullCloseOfferRequest :=
      { accountId := 7, account := ControllerAeneas.Proofs.exAcc,
        offers := [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)],
        debtKey := ControllerAeneas.Proofs.exKey, debtScaledBefore := (1000 * 10^9)#i128,
        borrowIndex := (10^27)#i128, assetDecimals := 18#u32, receivedAmount := 1500 }
    ∃ out next,
      liquidateFullCloseWithOfferFlow (.contract wLId) (.contract wPId) wBaseEnv req = ok (out, next) ∧
      out.netRepay = 1000 ∧
      out.excessRefund = 500 ∧
      out.debtScaledAfter = 0 ∧
      SacConservation.sacBalOf next.ctx.contractId next.state.store wLId = 1000 ∧
      SacConservation.sacBalOf next.ctx.contractId next.state.store wPId = 1500 := by
  intro req
  have hNeLP : wLId ≠ wPId := by decide
  have hAuthOk : HostBridge.requireAuth wBaseEnv (.contract wLId) = ok wBaseEnv :=
    ConcreteWitness.requireAuth_direct_invoker wBaseEnv wLId rfl rfl (by decide) rfl
  obtain ⟨e2, hTr2, hCtx2, hWf2, hAuth2, _, _, _, _⟩ :=
    ConcreteWitness.sacTransfer_wellFormed_ok (src := wLId) (dst := wPId) (amt := 1500)
      (auth' := wBaseEnv.state.auth) wCtx_permissive wBase_wf
      (by simp) (by simp) hNeLP (by norm_num) (by simp) (by simp [SacContractBalance.Fits])
      (by simp [SacContractBalance.Fits, hNeLP.symm])
      (ConcreteWitness.authorize_direct_invoker wBaseEnv.state wLId wBaseEnv.ctx rfl rfl (by decide) rfl)
  let nextTrk : InvokerAuth.Tracker :=
    { grantor := wPoolTracker.grantor,
      invocation := { root := wPoolTracker.invocation.root, consumed := [[]],
                      frames := [⟨⟨wSacId, "transfer", []⟩, some []⟩] } }
  have hStAuthP : StellarAsset.authorize e2.state (.contract wPId) (some e2.ctx) =
      .ok { e2.state with auth := { e2.state.auth with invokerTrackers := ([] : InvokerAuth.TrackerSet) ++ [nextTrk] } } := by
    simpa [nextTrk] using ConcreteWitness.authorize_grant_suffix e2.state wPId e2.ctx
      (cur := ⟨wSacId, "transfer", []⟩) (inv := ⟨wLId, "liquidate", []⟩) (rest := [])
      hWf2.noSigned (by simp [hAuth2, wBaseEnv, wInitAuth]) (by decide) rfl (by decide)
      (by simp [hAuth2, wBaseEnv, wInitAuth] : e2.state.auth.invokerTrackers = [] ++ [wPoolTracker])
      (fun _ ht => by simp at ht) rfl rfl rfl rfl rfl
  obtain ⟨e3, hTr3, hCtx3, hWf3, _, _, _, _, _⟩ :=
    ConcreteWitness.sacTransfer_wellFormed_ok (src := wPId) (dst := wLId) (amt := 500)
      (by rw [hCtx2]; exact wCtx_permissive) hWf2 (by simp) (by simp) hNeLP.symm (by norm_num)
      (by simp [ConcreteWitness.updateBal, hNeLP.symm])
      (by simp [ConcreteWitness.updateBal, SacContractBalance.Fits, hNeLP.symm])
      (by simp [ConcreteWitness.updateBal, SacContractBalance.Fits, hNeLP]) hStAuthP
  have hActDebtVal : ControllerAeneas.Proofs.clD
      1000000000000000000000000000000000000000 1000000000000000000000000000000000000 = 1000 := by
    unfold ControllerAeneas.Proofs.clD; norm_num
  have hBalL : SacConservation.sacBalOf e3.ctx.contractId e3.state.store wLId = 1000 := by
    have hEq := SacConservation.sacBalOf_eq_of_read (ConcreteWitness.sacBalanceRead_wellFormed (ctx := e3.ctx)
      (by rw [hCtx3, hCtx2]; exact wCtx_permissive) hWf3 (owner := wLId) (by simp))
    change SacConservation.sacBalOf e3.ctx.contractId e3.state.store wLId = _ at hEq
    rw [hEq]; simp [SacConservation.sacBalanceVal, ConcreteWitness.updateBal, hNeLP]
  have hBalP : SacConservation.sacBalOf e3.ctx.contractId e3.state.store wPId = 1500 := by
    have hEq := SacConservation.sacBalOf_eq_of_read (ConcreteWitness.sacBalanceRead_wellFormed (ctx := e3.ctx)
      (by rw [hCtx3, hCtx2]; exact wCtx_permissive) hWf3 (owner := wPId) (by simp))
    change SacConservation.sacBalOf e3.ctx.contractId e3.state.store wPId = _ at hEq
    rw [hEq]; simp [SacConservation.sacBalanceVal, ConcreteWitness.updateBal, hNeLP.symm]
  have hFind : [(ControllerAeneas.Proofs.exKey, 1500#i128)].find?
      (fun p => hubAssetKeyBEq p.1 req.debtKey) = some (ControllerAeneas.Proofs.exKey, 1500#i128) := by
    simp [req, (by decide : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true)]
  have hFlowOk : liquidateFullCloseWithOfferFlow (.contract wLId) (.contract wPId) wBaseEnv req =
      ok ({ offeredAmount := 1500, actualDebt := 1000, netRepay := 1000, excessRefund := 500,
            debtBurned := (1000 * 10^9)#i128.val, debtScaledAfter := 0 }, e3) := by
    simp [liquidateFullCloseWithOfferFlow, wAgg_two_same, hAuthOk, hFind, hTr2, hActDebtVal,
      computeDebtBurn, req, hTr3, show (1500#i128 : Std.I128).val = 1500 from rfl]
  exact ⟨_, e3, hFlowOk, rfl, rfl, rfl, hBalL, hBalP⟩

theorem bad_debt_gates_host_nonvacuous :
    let d10 : math.fp.Wad := (10 * 10^18)#i128
    let c4 : math.fp.Wad := (4 * 10^18)#i128
    let c6 : math.fp.Wad := (6 * 10^18)#i128
    let c12 : math.fp.Wad := (12 * 10^18)#i128
    let totals4 : risk.totals.AccountRiskTotals :=
      { total_collateral := c4, ltv_collateral := c4, weighted_collateral := c4,
        total_debt := d10, health_factor := (4 * 10^17)#i128 }
    let debtPos : types.DebtPositionRaw := { scaled_amount := (10 * 10^9)#i128 }
    let acc7 : types.Account :=
      { owner := 1, spoke_id := 1#u32, supply_positions := [],
        borrow_positions := [(ControllerAeneas.Proofs.exKey, debtPos)] }
    positions.liquidation.curve.is_socializable_bad_debt d10 c4 = ok true ∧
    positions.liquidation.curve.is_socializable_bad_debt d10 c6 = ok false ∧
    positions.liquidation.curve.is_socializable_bad_debt d10 c12 = ok false ∧
    (∃ cleanEnv env0 eClean,
      cleanEnv = { wBaseEnv with state := { wBaseEnv.state with auth :=
        { source := 0#256, frames := [⟨wSacId, "clean", []⟩, ⟨wCtrlId, "clean", []⟩],
          trackers := [], invokerTrackers := [] } } } ∧
      HostBridge.storageSet cleanEnv .persistent nftOwnerCodec 7 wOwnerA = ok env0 ∧
      executeBadDebtCleanupHost wCtrlId env0 7 acc7 totals4 = ok eClean ∧
      HostBridge.storageGet eClean .persistent accountCodec 7 = ok none ∧
      HostBridge.storageGet eClean .persistent nftOwnerCodec 7 = ok none) ∧
    (HostBridge.runAtomic (forceSocializeBadDebtFlow (.contract wOwnerA) (.contract wCtrlId) wCtrlId)
      wBaseEnv { accountId := 7, ctx := ControllerAeneas.Proofs.exCtx } = (.fail .panic, wBaseEnv)) := by
  intro d10 c4 c6 c12 totals4 debtPos acc7
  let cleanAuth : SourceAccountAuth.State :=
    { source := 0#256, frames := [⟨wSacId, "clean", []⟩, ⟨wCtrlId, "clean", []⟩],
      trackers := [], invokerTrackers := [] }
  let cleanEnv : EnvState := { wBaseEnv with state := { wBaseEnv.state with auth := cleanAuth } }
  obtain ⟨env0, hSetOwn, hCtx0, hAuth0, hSign0⟩ :=
    storageSet_exists cleanEnv .persistent nftOwnerCodec 7 wOwnerA (fun _ => rfl)
  obtain ⟨eRemAcc, hRemAcc, hCtxRA, hAuthRA, hSignRA⟩ :=
    storageRemove_exists env0 .persistent accountCodec 7 (by rw [hCtx0]; rfl)
  have hCtrlAtRemAcc : HostBridge.storageGet eRemAcc .persistent nftControllerCodec () = ok (some wCtrlId) := by
    rw [storageGet_frame_of_storageRemove (durR := .persistent) (codecR := nftControllerCodec) (keyR := ()) hRemAcc
        (fun h => (StorageCodecs.tagged_ne_of_tag_ne (tag1 := "NftCtrl") (tag2 := "Account") _ _ (by decide)) (congrArg Storage.Slot.key h)),
      storageGet_frame_of_storageSet (durR := .persistent) (codecR := nftControllerCodec) (keyR := ()) hSetOwn
        (fun h => (StorageCodecs.tagged_ne_of_tag_ne (tag1 := "NftCtrl") (tag2 := "NftOwner") _ _ (by decide)) (congrArg Storage.Slot.key h)),
      wBase_get_ctrl cleanAuth]
  have hCtrlAuth : HostBridge.requireAuth eRemAcc (.contract wCtrlId) = ok eRemAcc :=
    ConcreteWitness.requireAuth_direct_invoker eRemAcc wCtrlId (by rw [hSignRA, hSign0]; rfl)
      (by rw [hAuthRA, hAuth0]) (by decide) rfl
  have hOwnAtRemAcc : HostBridge.storageGet eRemAcc .persistent nftOwnerCodec 7 = ok (some wOwnerA) := by
    rw [storageGet_frame_of_storageRemove (durR := .persistent) (codecR := nftOwnerCodec) (keyR := 7) hRemAcc
        (fun h => nftOwnerCodec_key_ne_accountCodec_key 7 7 (congrArg Storage.Slot.key h)),
      HostBridge.storageGet_after_set hSetOwn (nftOwnerCodec_roundtrip _)]
  obtain ⟨eRemNft, hRemNft, _, _, _⟩ :=
    storageRemove_exists eRemAcc .persistent nftOwnerCodec 7 (by rw [hCtxRA, hCtx0]; rfl)
  let evTopics : List RuntimeVal := [.symbol "clean_bad_debt".toUTF8]
  let evData : RuntimeVal := .vector [.u64 (BitVec.ofNat 64 7),
    .int128 .signed totals4.total_debt.bv, .int128 .signed totals4.total_collateral.bv]
  let eClean : EnvState :=
    { eRemNft with state := { eRemNft.state with
        events := Events.publish eRemNft.state.events eRemNft.ctx.contractId evTopics evData } }
  have hBurnOk : positionNftBurn (.contract wCtrlId) eRemAcc 7 = ok (wOwnerA, eRemNft) := by
    simp [positionNftBurn, hCtrlAtRemAcc, hCtrlAuth, hOwnAtRemAcc, hRemNft]
  have hCleanOk : executeBadDebtCleanupHost wCtrlId env0 7 acc7 totals4 = ok eClean := by
    simp only [executeBadDebtCleanupHost, hRemAcc, hBurnOk, bind_ok]; rfl
  obtain ⟨hGetAccClean, hGetNftClean⟩ := executeBadDebtCleanupHost_spec hCleanOk
  exact ⟨(ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c4).2.2.mpr ⟨by decide, by decide⟩,
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c6).2.1 (by decide),
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c12).1 (by decide),
    ⟨cleanEnv, env0, eClean, rfl, hSetOwn, hCleanOk, hGetAccClean, hGetNftClean⟩,
    forceSocializeBadDebtFlow_non_admin_rolls_back (.contract wOwnerA) (.contract wCtrlId) wCtrlId wBaseEnv _ (by decide)⟩

theorem position_nft_and_delegates_host_nonvacuous :
    let debtAcc : types.Account :=
      { owner := 1, spoke_id := 1#u32, supply_positions := [],
        borrow_positions := [(ControllerAeneas.Proofs.exKey, { scaled_amount := 100#i128 })] }
    let emptyCtrlEnv : EnvState := wBaseEnv
    (HostBridge.runAtomic (positionNftMint (.contract wOwnerA)) emptyCtrlEnv wOwnerA =
      (.fail .panic, emptyCtrlEnv)) ∧
    (HostBridge.runAtomic (positionNftBurn (.contract wOwnerA)) emptyCtrlEnv 1 =
      (.fail .panic, emptyCtrlEnv)) ∧
    (HostBridge.runAtomic (fun e h => do let e' ← positionNftUpgrade (.contract wOwnerA) e h; ok ((), e'))
      emptyCtrlEnv 42 = (.fail .panic, emptyCtrlEnv)) ∧
    (∃ eDebt,
      HostBridge.storageSet emptyCtrlEnv .persistent accountCodec 1 debtAcc = ok eDebt ∧
      HostBridge.runAtomic (fun e id => do let e' ← controllerCleanupAccountAndBurnNft wCtrlId e id; ok ((), e'))
        eDebt 1 = (.fail .assertionFailure, eDebt)) ∧
    (∃ e1 e2 e3,
      positionNftMint (.contract wCtrlId)
        { emptyCtrlEnv with state := { emptyCtrlEnv.state with auth :=
          { source := 0#256, frames := [⟨wSacId, "m", []⟩, ⟨wCtrlId, "m", []⟩],
            trackers := [], invokerTrackers := [] } } }
        wOwnerA = ok (1, e1) ∧
      addDelegateFlow wOwnerA
        { e1 with state := { e1.state with auth := wInitAuth } } 1 wDelegateD true = ok e2 ∧
      positionNftTransfer wOwnerA wOwnerB e2 1 = ok e3 ∧
      getDelegates e3 1 wOwnerB = ok [] ∧
      isOwnerOrDelegate e3 1 wDelegateD wOwnerB true = ok false) := by
  intro debtAcc emptyCtrlEnv
  have hCtrlBase : HostBridge.storageGet emptyCtrlEnv .persistent nftControllerCodec () = ok (some wCtrlId) :=
    wBase_get_ctrl wInitAuth
  obtain ⟨eDebt, hSetDebt, _, _, _⟩ :=
    storageSet_exists emptyCtrlEnv .persistent accountCodec 1 debtAcc (fun _ => rfl)
  have hFitDebt : AccountHandlesFit debtAcc :=
    ⟨by simp [debtAcc], fun _ hp => by simp [debtAcc] at hp,
     fun p hp => by simp [debtAcc, ControllerAeneas.Proofs.exKey] at hp; rcases hp with rfl; norm_num⟩
  let mAuth : SourceAccountAuth.State :=
    { source := 0#256, frames := [⟨wSacId, "m", []⟩, ⟨wCtrlId, "m", []⟩], trackers := [], invokerTrackers := [] }
  let mEnv : EnvState := { emptyCtrlEnv with state := { emptyCtrlEnv.state with auth := mAuth } }
  have hNextM : HostBridge.storageGet mEnv .persistent nftNextIdCodec () = ok none := by
    have hk3 := StorageCodecs.tagged_ne_sacBalanceKey "NftNextId" [] wLId (by decide)
    have hk4 := StorageCodecs.tagged_ne_sacBalanceKey "NftNextId" [] wPId (by decide)
    have hk5 := StorageCodecs.tagged_ne_of_tag_ne (tag1 := "NftNextId") (tag2 := "NftCtrl") [] [] (by decide)
    simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
      Storage.enforce, Storage.Access.permits, Storage.Context.slot, Storage.valueAt,
      mEnv, emptyCtrlEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx, nftNextIdCodec, nftControllerCodec, hk3, hk4, hk5]
  obtain ⟨m1, hSetOwn1, hCtxM1, _, hSignM1⟩ :=
    storageSet_exists mEnv .persistent nftOwnerCodec 1 wOwnerA (fun _ => rfl)
  obtain ⟨e1, hSetNxt1, hCtxM2, _, hSignM2⟩ :=
    storageSet_exists m1 .persistent nftNextIdCodec () 2 (fun slot => by rw [hCtxM1]; rfl)
  have hCtrlM : HostBridge.storageGet mEnv .persistent nftControllerCodec () = ok (some wCtrlId) :=
    wBase_get_ctrl mAuth
  have hMintOk : positionNftMint (.contract wCtrlId) mEnv wOwnerA = ok (1, e1) := by
    simp [positionNftMint, hCtrlM,
      ConcreteWitness.requireAuth_direct_invoker mEnv wCtrlId rfl rfl (by decide) rfl,
      hNextM, hSetOwn1, hSetNxt1]
  let e1A : EnvState := { e1 with state := { e1.state with auth := wInitAuth } }
  have hAuthA : HostBridge.requireAuth e1A (.contract wOwnerA) = ok e1A :=
    ConcreteWitness.requireAuth_direct_invoker e1A wOwnerA
      (by change e1.state.signedAuthorization = none; rw [hSignM2, hSignM1]; rfl) rfl (by decide) rfl
  have hOwnE1A : HostBridge.storageGet e1A .persistent nftOwnerCodec 1 = ok (some wOwnerA) := by
    change HostBridge.storageGet e1 .persistent nftOwnerCodec 1 = ok (some wOwnerA)
    rw [storageGet_frame_of_storageSet (durR := .persistent) (codecR := nftOwnerCodec) (keyR := 1) hSetNxt1
        (fun h => (StorageCodecs.tagged_ne_of_tag_ne (tag1 := "NftOwner") (tag2 := "NftNextId") _ _ (by decide)) (congrArg Storage.Slot.key h)),
      HostBridge.storageGet_after_set hSetOwn1 (nftOwnerCodec_roundtrip _)]
  have hNoDelE1A : HostBridge.storageGet e1A .persistent delegateCodec 1 = ok none := by
    have hNoDelM : HostBridge.storageGet mEnv .persistent delegateCodec 1 = ok none := by
      have hk3 := StorageCodecs.tagged_ne_sacBalanceKey "Delegates" [.u64 (BitVec.ofNat 64 1)] wLId (by decide)
      have hk4 := StorageCodecs.tagged_ne_sacBalanceKey "Delegates" [.u64 (BitVec.ofNat 64 1)] wPId (by decide)
      have hk5 := StorageCodecs.tagged_ne_of_tag_ne (tag1 := "Delegates") (tag2 := "NftCtrl") [RuntimeVal.u64 (BitVec.ofNat 64 1)] [] (by decide)
      simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
        Storage.enforce, Storage.Access.permits, Storage.Context.slot, Storage.valueAt,
        mEnv, emptyCtrlEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx, delegateCodec, nftControllerCodec, hk3, hk4, hk5]
    change HostBridge.storageGet e1 .persistent delegateCodec 1 = ok none
    rw [storageGet_frame_of_storageSet (durR := .persistent) (codecR := delegateCodec) (keyR := 1) hSetNxt1
        (fun h => (StorageCodecs.tagged_ne_of_tag_ne (tag1 := "Delegates") (tag2 := "NftNextId") _ _ (by decide)) (congrArg Storage.Slot.key h)),
      storageGet_frame_of_storageSet (durR := .persistent) (codecR := delegateCodec) (keyR := 1) hSetOwn1
        (fun h => (nftOwnerCodec_key_ne_delegateCodec_key 1 1).symm (congrArg Storage.Slot.key h)),
      hNoDelM]
  obtain ⟨e2, hSetDel, hCtxDel, hAuthDel, hSignDel⟩ :=
    storageSet_exists e1A .persistent delegateCodec 1 { grantedBy := wOwnerA, delegates := [wDelegateD] }
      (fun slot => by rw [hCtxM2, hCtxM1]; rfl)
  have hAddOk : addDelegateFlow wOwnerA e1A 1 wDelegateD true = ok e2 := by
    simp [addDelegateFlow, hAuthA, hOwnE1A, getDelegates, hNoDelE1A, hSetDel]
  have hAuthE2 : HostBridge.requireAuth e2 (.contract wOwnerA) = ok e2 :=
    ConcreteWitness.requireAuth_direct_invoker e2 wOwnerA
      (by rw [hSignDel]; change e1.state.signedAuthorization = none; rw [hSignM2, hSignM1]; rfl)
      (by rw [hAuthDel]; rfl) (by decide) rfl
  have hOwnE2 : HostBridge.storageGet e2 .persistent nftOwnerCodec 1 = ok (some wOwnerA) := by
    rw [storageGet_frame_of_storageSet (durR := .persistent) (codecR := nftOwnerCodec) (keyR := 1) hSetDel
        (fun h => nftOwnerCodec_key_ne_delegateCodec_key 1 1 (congrArg Storage.Slot.key h)), hOwnE1A]
  obtain ⟨e3, hSetOwn2, _, _, _⟩ :=
    storageSet_exists e2 .persistent nftOwnerCodec 1 wOwnerB (fun slot => by rw [hCtxDel, hCtxM2, hCtxM1]; rfl)
  have hXferOk : positionNftTransfer wOwnerA wOwnerB e2 1 = ok e3 := by
    simp [positionNftTransfer, hAuthE2, hOwnE2, hSetOwn2]
  have hInv := nft_transfer_invalidates_prior_owner_delegates wOwnerA wOwnerB wDelegateD 1
    e1A e2 e3 (by decide) hAddOk hXferOk
  exact ⟨positionNftMint_non_controller_rolls_back (.contract wOwnerA) emptyCtrlEnv wOwnerA wCtrlId hCtrlBase (by decide),
    positionNftBurn_non_controller_rolls_back (.contract wOwnerA) emptyCtrlEnv 1 wCtrlId hCtrlBase (by decide),
    positionNftUpgrade_non_controller_rolls_back (.contract wOwnerA) emptyCtrlEnv 42 wCtrlId hCtrlBase (by decide),
    ⟨eDebt, hSetDebt, controllerCleanupBurn_indebted_rolls_back wCtrlId eDebt 1 debtAcc
      (HostBridge.storageGet_after_set hSetDebt (accountCodec_roundtrip_of_handlesFit hFitDebt)) (by simp [debtAcc])⟩,
    ⟨e1, e2, e3, hMintOk, hAddOk, hXferOk, hInv.2.1, hInv.2.2.1 (by decide)⟩⟩

end ExtendedNonVacuity

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
