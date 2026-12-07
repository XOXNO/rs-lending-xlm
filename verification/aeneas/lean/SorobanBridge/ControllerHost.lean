import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.HealthAfterPlan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Validate
import Audit

/-! # ControllerAeneas ↔ SorobanLean Host Arithmetic & Full Liquidation Invariant Chain

1. Connects `controller_aeneas.aeneas_soroban_shim.I256.*` bit-for-bit to
   `SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
   against untouched production `ControllerAeneas` code.
2. Reuses `SorobanLeanAeneas.{HostBridge,SacConservation}` for SAC balance conservation and
   proves controller `accountCodec` storage disjointness & round-trip decoding.
3. Composes `SorobanLeanAeneas.HostBridge` (`requireAuth`, `sacTransfer`, `storageSet`,
   `emitEvent`, `runAtomic`) with the Aeneas-extracted controller liquidation pipeline
   (`LiquidationCurve::from_config`, `normalize_repayment_plan`, `build_liquidation_plan`,
   `LiquidationPlan::validate`, `apply_liquidation_repayments`, `scale_seizures_to_received`,
   `calculate_account_risk_totals`, `check_bad_debt_after_liquidation`), establishing the full
   liquidation invariant chain:
   - Repayment conservation (`normalize_repayment_plan`: `kept + refunded = offered`,
     `NormalizedRepaymentPlan::validate`),
   - Per-position seizure cap & validation (`build_liquidation_plan`: `0 < seized ≤ held`,
     `INV-LIQ-02`, distinct seized markets `Nodup`, `LiquidationPlan::validate`, `SeizeEntryValid`),
   - Underdelivery proportional scaling (`underdelivery_scales_seizures`, `INV-LIQ-03`,
     preserving `0 ≤ scaled_seized ≤ held` and `Nodup`),
   - Post-liquidation health-factor preservation (`health_after_executed_plan`),
   - Bad-debt socialization threshold (`check_bad_debt_after_liquidation`, `INV-LIQ-04`),
   - SAC balance conservation + persistent storage slot isolation + persisted `Account`
     derivation & `HostBridge.storageGet` round-trip (`applyLiquidationToAccount`,
     `deriveRepayTransferAmount`) + `"liquidate"` event integrity (`inSuccessfulCall = true`)
     + unauthorized & failed-plan atomic rollback, and
   - Concrete non-vacuity witnesses for host SAC/storage transitions, constructive account
     mutation, derived transfer amounts, and controller arithmetic.
-/

namespace SorobanBridge.ControllerHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLean.SDK
open SorobanLeanAeneas
open controller_aeneas

/-! ## 1. Host I256 Arithmetic Correspondence -/

section I256Equiv

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    aeneas_soroban_shim.I256.from_i128 env i =
      ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  HostBridge.I256.from_i128_eq_sdk i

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
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    aeneas_soroban_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (HostBridge.I256.divisionError rhs.toInt) :=
  HostBridge.I256.rem_eq_host lhs rhs

end I256Equiv

/-! ## 2. Account Codec & SAC Balance Conservation -/

/-- **SAC self-transfer balance conservation.** Transferring from an address to itself preserves
its balance and non-negativity. -/
theorem sacTransfer_self_preserves_balance {env next : EnvState}
    {who : StellarAsset.Address} {amt before : Int}
    (hTransfer : HostBridge.sacTransfer env who who amt = ok next)
    (hBefore : StellarAsset.rawBalance env.ctx env.state who = .ok (before, env.state)) :
    0 ≤ amt ∧ 0 ≤ before ∧
      ∃ afterState, StellarAsset.rawBalance next.ctx next.state who = .ok (before, afterState) :=
  SacConservation.sacTransfer_self_preserves_balance hTransfer hBefore

private def encodeSupplyPos (p : types.HubAssetKey × types.AccountPositionRaw) : RuntimeVal :=
  .vector
    [ .u32 p.1.hub_id.bv, .u64 (BitVec.ofNat 64 p.1.asset),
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

/-- Persistent storage codec for controller `Account` state keyed by account handle `u64`. -/
def accountCodec : Storage.Codec Nat RuntimeVal types.Account RuntimeVal HostError where
  encodeKey accountId := .vector [.symbol "Account".toUTF8, .u64 (BitVec.ofNat 64 accountId)]
  encodeValue acc := .vector
    [ .u64 (BitVec.ofNat 64 acc.owner), .u32 acc.spoke_id.bv,
      .vector (acc.supply_positions.map encodeSupplyPos),
      .vector (acc.borrow_positions.map encodeDebtPos) ]
  decodeValue
    | .vector [.u64 owner, .u32 spoke, .vector sups, .vector debts] => do
      let supply_positions ← sups.mapM decodeSupplyPos
      let borrow_positions ← debts.mapM decodeDebtPos
      return { owner := owner.toNat, spoke_id := ⟨spoke⟩, supply_positions, borrow_positions }
    | _ => .error HostError.unexpectedType

/-- Controller `Account` storage keys are unconditionally disjoint from every SAC balance key. -/
theorem accountCodec_key_ne_sac_key (accountId : Nat) (owner : Auth.ContractId) :
    accountCodec.encodeKey accountId ≠ SacContractBalance.key owner := by
  intro h
  simp [accountCodec, SacContractBalance.key] at h

theorem accountCodec_slot_ne_sac_slot (ctx : LedgerState.StorageContext)
    (accountId : Nat) (owner : Auth.ContractId) :
    ctx.slot .persistent (accountCodec.encodeKey accountId) ≠
      ctx.slot .persistent (SacContractBalance.key owner) := by
  intro h
  exact accountCodec_key_ne_sac_key accountId owner (by
    simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) h)

/-- Predicate stating that all `Address` handles stored in an `Account` fit in `u64`
(the width encoded by `accountCodec`). -/
def AccountHandlesFit (acc : types.Account) : Prop :=
  acc.owner < 2^64 ∧
  (∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
    p.1.asset < 2^64) ∧
  (∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)),
    p.1.asset < 2^64)

private theorem except_mapM_roundtrip {α β E : Type} (enc : α → β) (dec : β → Except E α)
    (P : α → Prop) (h1 : ∀ p, P p → dec (enc p) = .ok p) :
    ∀ l : List α, (∀ p ∈ l, P p) → (l.map enc).mapM dec = .ok l
  | [], _ => rfl
  | p :: tl, hl => by
    have htl := except_mapM_roundtrip enc dec P h1 tl (fun q hq => hl q (by simp [hq]))
    simp [List.mapM_cons, h1 p (hl p (by simp)), htl, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- `accountCodec` decodes back any `Account` whose owner and asset handles fit in `u64`. -/
theorem accountCodec_roundtrip (acc : types.Account)
    (hOwner : acc.owner < 2^64)
    (hSup : ∀ p ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      p.1.asset < 2^64)
    (hDebt : ∀ p ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)),
      p.1.asset < 2^64) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc := by
  have hSupMap := except_mapM_roundtrip encodeSupplyPos decodeSupplyPos
    (fun p => p.1.asset < 2^64) (fun ⟨⟨hid, ast⟩, ⟨sa, lt, lb, ltv, lf⟩⟩ hp => by
      simp only [encodeSupplyPos, decodeSupplyPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp])
  have hDebtMap := except_mapM_roundtrip encodeDebtPos decodeDebtPos
    (fun p => p.1.asset < 2^64) (fun ⟨⟨hid, ast⟩, ⟨sa⟩⟩ hp => by
      simp only [encodeDebtPos, decodeDebtPos, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hp])
  rcases acc with ⟨owner, spoke, sups, debts⟩
  simp only [accountCodec, hSupMap sups hSup, hDebtMap debts hDebt,
    BitVec.toNat_ofNat, Nat.mod_eq_of_lt hOwner, Bind.bind, Except.bind, Pure.pure, Except.pure]

theorem accountCodec_roundtrip_of_handlesFit {acc : types.Account} (hFit : AccountHandlesFit acc) :
    accountCodec.decodeValue (accountCodec.encodeValue acc) = .ok acc :=
  accountCodec_roundtrip acc hFit.1 hFit.2.1 hFit.2.2

/-! ## 2b. Constructive Post-Liquidation Account Mutation & Derived SAC Transfer -/

/-- Decidable equality check on `types.HubAssetKey`. -/
def hubAssetKeyBEq (a b : types.HubAssetKey) : Bool :=
  decide (a.hub_id = b.hub_id ∧ a.asset = b.asset)

theorem hubAssetKeyBEq_eq_true_iff (a b : types.HubAssetKey) :
    hubAssetKeyBEq a b = true ↔ a = b := by
  rcases a with ⟨ha, aa⟩
  rcases b with ⟨hb, ab⟩
  simp [hubAssetKeyBEq]

/-- Planned SAC token transfer amount for `repayAsset` summed across all matching entries of
`plan.repayment.repaid`. -/
def plannedRepayAmountForAsset (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Int :=
  ((repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset))).map
    (fun e => e.amount.val)).sum

/-- Derives the exact positive SAC transfer amount for `repayAsset` directly from
`plan.repayment.repaid`: requires `repaid` to be non-empty, EVERY entry `e ∈ repaid` to match
`repayAsset` (`e.hub_asset.asset = repayAsset`) so that a single `HostBridge.sacTransfer` settles
every debt leg burned by `applyLiquidationToAccount` (rejecting multi-asset plans with unsettled
assets), and every entry to carry a strictly positive `amount` (matching
`require_non_empty_payments` in `mod.rs` and `GenericError::AmountMustBePositive` in `apply.rs`).
Returns the sum of all entry amounts `repaid.foldl (fun acc e => acc + e.amount.val) 0` with no
omitted entries. -/
def deriveRepayTransferAmount (repaid : List types.RepayEntry)
    (repayAsset : aeneas_soroban_shim.Address) : Result Int :=
  if repaid.isEmpty then
    fail .assertionFailure
  else if repaid.all (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) then
    ok (repaid.foldl (fun acc e => acc + e.amount.val) 0)
  else
    fail .assertionFailure

private theorem foldl_add_eq_acc_add_map_sum {α : Type} (f : α → Int) :
    ∀ (l : List α) (acc : Int), l.foldl (fun a x => a + f x) acc = acc + (l.map f).sum
  | [], acc => by simp
  | x :: tl, acc => by
    simp only [List.foldl_cons, List.map_cons, List.sum_cons]
    rw [foldl_add_eq_acc_add_map_sum f tl (acc + f x)]; omega

/-- Exact characterization of `deriveRepayTransferAmount`: whenever it returns `ok amt`,
EVERY entry `e ∈ repaid` has `e.hub_asset.asset = repayAsset` and `0 < e.amount.val`,
`0 < amt`, at least one entry exists (`repaid ≠ []`), and `amt` equals the exact sum of ALL
repaid entry amounts (`repaid.foldl (fun acc e => acc + e.amount.val) 0`,
`ControllerAeneas.Proofs.amtSum repaid`, and `plannedRepayAmountForAsset repaid repayAsset`)
with no omitted or unsettled entries. -/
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
    by_cases hAll : repaid.all
        (fun e => decide (e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val)) = true
    · simp only [hAll, ↓reduceIte, ok.injEq] at h
      subst h
      have hNe : repaid ≠ [] := fun hNil => hEmp (by simp [hNil])
      have hAllProp : ∀ e ∈ repaid, e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val :=
        fun e he => by simpa using List.all_eq_true.mp hAll e he
      have hFoldEqSum : repaid.foldl (fun acc e => acc + e.amount.val) 0 =
          (repaid.map (fun e => e.amount.val)).sum := by
        simpa using foldl_add_eq_acc_add_map_sum (fun e : types.RepayEntry => e.amount.val) repaid 0
      have hFiltEq : repaid.filter (fun e => decide (e.hub_asset.asset = repayAsset)) = repaid :=
        List.filter_eq_self.mpr fun e he => by simp [(hAllProp e he).1]
      obtain ⟨e0, he0⟩ := List.exists_mem_of_ne_nil repaid hNe
      have hPosSum : 0 < (repaid.map (fun e => e.amount.val)).sum := by
        have hnn : ∀ x ∈ repaid.map (fun e => e.amount.val), 0 ≤ x := by
          simp only [List.mem_map]; rintro _ ⟨e, he, rfl⟩; exact (hAllProp e he).2.le
        have hle := List.single_le_sum hnn e0.amount.val (List.mem_map.mpr ⟨e0, he0, rfl⟩)
        linarith [(hAllProp e0 he0).2]
      exact ⟨rfl, by unfold ControllerAeneas.Proofs.amtSum; exact hFoldEqSum,
        by unfold plannedRepayAmountForAsset; rw [hFiltEq, hFoldEqSum],
        hFoldEqSum ▸ hPosSum, fun e he => (hAllProp e he).1,
        fun e he => (hAllProp e he).2, ⟨e0, he0, hAllProp e0 he0⟩⟩
    · simp only [hAll, Bool.false_eq_true, ↓reduceIte] at h
      simp [Result.fail_eq_vis] at h

theorem deriveRepayTransferAmount_nil_fail (repayAsset : aeneas_soroban_shim.Address) :
    deriveRepayTransferAmount [] repayAsset = fail .assertionFailure := by
  simp [deriveRepayTransferAmount]

/-- Any repayment plan containing an entry whose asset differs from `repayAsset` (an unsettled
multi-asset repayment leg) is rejected cleanly by `deriveRepayTransferAmount`. -/
theorem deriveRepayTransferAmount_unsettled_asset_fail
    (repaid : List types.RepayEntry) (repayAsset : aeneas_soroban_shim.Address)
    (hUnsettled : ∃ e ∈ repaid, e.hub_asset.asset ≠ repayAsset) :
    deriveRepayTransferAmount repaid repayAsset = fail .assertionFailure := by
  obtain ⟨e, he, hNe⟩ := hUnsettled
  have hNotEmp : repaid.isEmpty = false := by
    cases repaid with
    | nil => simp at he
    | cons _ _ => rfl
  have hAllFalse :
      repaid.all (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) = false := by
    cases hAll : repaid.all
        (fun x => decide (x.hub_asset.asset = repayAsset ∧ 0 < x.amount.val)) with
    | false => rfl
    | true =>
      have hMem : e.hub_asset.asset = repayAsset ∧ 0 < e.amount.val := by
        simpa using List.all_eq_true.mp hAll e he
      exact absurd hMem.1 hNe
  unfold deriveRepayTransferAmount
  rw [hNotEmp, hAllFalse]
  rfl

/-- Total scaled supply shares seized for hub asset `k` across `scaledSeized`. -/
def seizedScaledForKey (scaledSeized : List types.SeizeEntry) (k : types.HubAssetKey) : Int :=
  ((scaledSeized.filter (fun s => hubAssetKeyBEq s.hub_asset k)).map
    (fun s => s.scaled_amount.val)).sum

/-- Total repaid token amount for hub asset `k` across `repaid`. -/
def repaidAmountForKey (repaid : List types.RepayEntry) (k : types.HubAssetKey) : Int :=
  ((repaid.filter (fun r => hubAssetKeyBEq r.hub_asset k)).map
    (fun r => r.amount.val)).sum

theorem seizedScaledForKey_eq_zero_of_not_mem (scaledSeized : List types.SeizeEntry)
    (k : types.HubAssetKey) (hNotMem : k ∉ scaledSeized.map (fun s => s.hub_asset)) :
    seizedScaledForKey scaledSeized k = 0 := by
  unfold seizedScaledForKey
  have hNil : scaledSeized.filter (fun s => hubAssetKeyBEq s.hub_asset k) = [] := by
    rw [List.filter_eq_nil_iff]
    intro s hs hEq
    exact hNotMem (List.mem_map.mpr ⟨s, hs, (hubAssetKeyBEq_eq_true_iff s.hub_asset k).mp hEq⟩)
  rw [hNil]
  rfl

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
    · have hNil : tl.filter (fun y => hubAssetKeyBEq y.hub_asset s.hub_asset) = [] := by
        rw [List.filter_eq_nil_iff]
        intro y hy hEq
        exact hNodup.1 (List.mem_map.mpr ⟨y, hy, (hubAssetKeyBEq_eq_true_iff _ _).mp hEq⟩)
      have hSelf : hubAssetKeyBEq s.hub_asset s.hub_asset = true :=
        (hubAssetKeyBEq_eq_true_iff _ _).mpr rfl
      simp [hSelf, hNil]
    · have hNe : hubAssetKeyBEq x.hub_asset s.hub_asset = false := by
        cases hB : hubAssetKeyBEq x.hub_asset s.hub_asset with
        | false => rfl
        | true =>
          have hEq := (hubAssetKeyBEq_eq_true_iff _ _).mp hB
          exact absurd (hEq ▸ List.mem_map_of_mem htl) hNodup.1
      simp [hNe]
      exact ih hNodup.2 htl

/-- Debt scaled-share burn for a debt position with scaled balance `t`, borrow index `ib`,
asset decimals `dec`, and repaid token amount `repayAmt`, matching `resolve_repay` and
`ControllerAeneas.Proofs.DebtStep`:
* `0` when `repayAmt ≤ 0`,
* full burn `t` when `clD (t * ib) (10^27 * 10^(27 - dec)) ≤ repayAmt`,
* floor burn `⌊repayAmt * 10^(27 - dec) * 10^27 / ib⌋` otherwise. -/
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
  · rename_i hPos
    split
    · exact ⟨ht, le_refl _⟩
    · rename_i hLt
      have hDPos : (0 : Int) < 10^27 * 10^(27 - dec) := by positivity
      have hNumNonneg : 0 ≤ repayAmt * 10^(27 - dec) * 10^27 := by
        have : (0 : Int) ≤ 10^(27 - dec) := by positivity
        have : (0 : Int) ≤ 10^27 := by positivity
        nlinarith
      have hBurn0 : 0 ≤ repayAmt * 10^(27 - dec) * 10^27 / ib :=
        Int.ediv_nonneg hNumNonneg hib.le
      have hClBounds := ControllerAeneas.Proofs.sz_clD_bounds (t * ib) (10^27 * 10^(27 - dec)) hDPos
      have hMulLt : repayAmt * (10^27 * 10^(27 - dec)) < t * ib := by
        have h1 : repayAmt * (10^27 * 10^(27 - dec)) ≤
            (ControllerAeneas.Proofs.clD (t * ib) (10^27 * 10^(27 - dec)) - 1) *
              (10^27 * 10^(27 - dec)) :=
          mul_le_mul_of_nonneg_right (by omega) hDPos.le
        linarith
      have hBurnLe : repayAmt * 10^(27 - dec) * 10^27 / ib ≤ t :=
        ControllerAeneas.Proofs.sz_div_le_of _ _ _ hib (by nlinarith)
      exact ⟨hBurn0, hBurnLe⟩

/-- Applies `scaledSeized` to a single supply position with checked non-negative subtraction,
preserving all risk stamps (`liquidation_threshold`, `liquidation_bonus`, `loan_to_value`,
`liquidation_fees`) and returning the entry identically when untouched (`delta = 0`). -/
def applySupplyPos (scaledSeized : List types.SeizeEntry)
    (entry : types.HubAssetKey × types.AccountPositionRaw) :
    Result (types.HubAssetKey × types.AccountPositionRaw) :=
  let k := entry.1
  let pos := entry.2
  let delta := seizedScaledForKey scaledSeized k
  if decide (0 ≤ delta ∧ delta ≤ pos.scaled_amount.val) then
    if delta = 0 then
      ok (k, pos)
    else
      match IScalar.tryMkOpt .I128 (pos.scaled_amount.val - delta) with
      | some nextScaled => ok (k, { pos with scaled_amount := nextScaled })
      | none => fail .integerOverflow
  else
    fail .assertionFailure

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

/-- Applies `scaledSeized` across the account's supply map, rejecting negative seizure entries
or seizure entries targeting a market absent from `sups`. -/
def applySupplySeizures
    (sups : List (types.HubAssetKey × types.AccountPositionRaw))
    (scaledSeized : List types.SeizeEntry) :
    Result (List (types.HubAssetKey × types.AccountPositionRaw)) :=
  if scaledSeized.all (fun s => decide (0 ≤ s.scaled_amount.val) &&
      sups.any (fun e => hubAssetKeyBEq e.1 s.hub_asset)) then
    resultMapM (applySupplyPos scaledSeized) sups
  else
    fail .assertionFailure

/-- Applies `repaid` to a single debt position using `computeDebtBurn`, rejecting negative debt
or invalid index/decimals and returning the entry identically when untouched. -/
def applyDebtPos (repaid : List types.RepayEntry)
    (entry : types.HubAssetKey × types.DebtPositionRaw) :
    Result (types.HubAssetKey × types.DebtPositionRaw) :=
  let k := entry.1
  let debt := entry.2
  match repaid.filter (fun r => hubAssetKeyBEq r.hub_asset k) with
  | [] =>
    if decide (0 ≤ debt.scaled_amount.val) then
      ok (k, debt)
    else
      fail .assertionFailure
  | r :: rest =>
    let repayAmt := ((r :: rest).map (fun e => e.amount.val)).sum
    let ib := r.market_index.borrow_index.val
    let dec := r.feed.asset_decimals.val
    if decide (0 ≤ debt.scaled_amount.val ∧ 0 ≤ repayAmt ∧ 0 < ib ∧ dec ≤ 18) then
      let burn := computeDebtBurn debt.scaled_amount.val ib dec repayAmt
      if decide (0 ≤ burn ∧ burn ≤ debt.scaled_amount.val) then
        match IScalar.tryMkOpt .I128 (debt.scaled_amount.val - burn) with
        | some nextScaled => ok (k, { scaled_amount := nextScaled })
        | none => fail .integerOverflow
      else
        fail .assertionFailure
    else
      fail .assertionFailure

/-- Applies `repaid` across the account's borrow map, rejecting negative repayment entries
or repayment entries targeting a debt market absent from `debts`. -/
def applyDebtRepayments
    (debts : List (types.HubAssetKey × types.DebtPositionRaw))
    (repaid : List types.RepayEntry) :
    Result (List (types.HubAssetKey × types.DebtPositionRaw)) :=
  if repaid.all (fun r => decide (0 ≤ r.amount.val) &&
      debts.any (fun e => hubAssetKeyBEq e.1 r.hub_asset)) then
    resultMapM (applyDebtPos repaid) debts
  else
    fail .assertionFailure

/-- **Constructive, deterministic post-liquidation account mutation** mirroring
`contracts/controller/src/positions/liquidation/mod.rs` and `apply.rs`:
* Preserves `owner` and `spoke_id` strictly.
* Reduces every supply position's `scaled_amount` by the exact `scaledSeized` share amount
  (checked `0 ≤ s - seized ≤ s`, preserving all risk stamps and leaving un-seized supply
  markets unchanged).
* Reduces every debt position's `scaled_amount` by the exact `computeDebtBurn` share delta
  from `repaid` (leaving un-repaid debt markets unchanged), OR clears residual debt
  (`borrow_positions := []`) when `socializeBadDebt = true` (which liquidation flows invoke
  if and only if `positions.liquidation.curve.is_socializable_bad_debt postDebt postCol = ok true`). -/
def applyLiquidationToAccount
    (acc : types.Account)
    (repaid : List types.RepayEntry)
    (scaledSeized : List types.SeizeEntry)
    (socializeBadDebt : Bool) : Result types.Account := do
  let nextSupply ← applySupplySeizures acc.supply_positions scaledSeized
  let nextBorrow ←
    if socializeBadDebt then ok []
    else applyDebtRepayments acc.borrow_positions repaid
  ok { owner := acc.owner,
       spoke_id := acc.spoke_id,
       supply_positions := nextSupply,
       borrow_positions := nextBorrow }

/-- Per-entry supply postcondition guaranteed by `applySupplyList` / `applyLiquidationToAccount`. -/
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

/-- Per-entry debt postcondition guaranteed by `applyDebtList` / `applyLiquidationToAccount`
when `socializeBadDebt = false`. -/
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
  unfold applySupplyPos at h
  dsimp only at h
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
    set repayAmt := ((r :: rest).map (fun x => x.amount.val)).sum with hAmtDef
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
            have hRepEq : repaidAmountForKey repaid e.1 = repayAmt := by
              unfold repaidAmountForKey; rw [hFilt]
            rw [hRepEq, hMk.1]
      · simp [hBurn, Result.fail_eq_vis] at h
    · simp [hDom, Result.fail_eq_vis] at h

/-- **Structural invariants of `applyLiquidationToAccount`:**
1. `owner` and `spoke_id` are strictly preserved (`nextAcc.owner = acc.owner`,
   `nextAcc.spoke_id = acc.spoke_id`).
2. Every supply position keeps its key/order/risk stamps, decreases in `scaled_amount` by the
   exact `seizedScaledForKey scaledSeized k`, stays in `[0, old_scaled]`, and every un-seized
   supply market is literally unchanged.
3. Residual debt is cleared (`borrow_positions = []`) when `socializeBadDebt = true`; when
   `socializeBadDebt = false`, every debt position keeps its key/order, decreases in
   `scaled_amount` by `computeDebtBurn`, stays in `[0, old_scaled]`, every un-repaid debt market
   is literally unchanged, and non-empty debt is never cleared wholesale. -/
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
  refine ⟨hDebtRel, fun hNe hNil => ?_⟩
  have hLen := hDebtRel.length_eq
  rw [show nextBorrow = [] from hNil, List.length_nil] at hLen
  exact hNe (List.eq_nil_of_length_eq_zero hLen)

/-- `applyLiquidationToAccount` preserves `AccountHandlesFit` (so `accountCodec_roundtrip`
holds automatically on the persisted post-liquidation account). -/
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
    rw [hRel.1]; exact hFit.2.1 e he
  · cases hSoc : socializeBadDebt with
    | true => rw [hSocT hSoc]; intro p hp; simp at hp
    | false =>
      intro p hp
      obtain ⟨e, he, hRel⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right (hSocF hSoc).1 p hp
      rw [hRel.1]; exact hFit.2.2 e he

/-- `applyLiquidationToAccount` preserves distinct supply and borrow map keys (`Nodup`). -/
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
    intro V R l₁ l₂ hf hK
    induction hf with
    | nil => rfl
    | cons hab _ ih => simp [hK _ _ hab, ih]
  exact ⟨hMapEq hSupRel (fun _ _ h => h.1), fun hNoSoc => hMapEq (hSocF hNoSoc).1 (fun _ _ h => h.1)⟩

private theorem forall2_supplyPostRel_to_supplyAfter
    {scaledSeized : List types.SeizeEntry}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    {l₁ l₂ : List (types.HubAssetKey × types.AccountPositionRaw)}
    (hRel : List.Forall₂ (SupplyPostRel scaledSeized) l₁ l₂)
    (hMatch : ∀ e ∈ l₁, seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G) l₁ l₂ := by
  induction hRel with
  | nil => exact List.Forall₂.nil
  | @cons a b l₁ l₂ hab _ ih =>
    refine List.Forall₂.cons ?_ (ih (fun e he => hMatch e (by simp [he])))
    exact ⟨hab.1, by rw [hab.2.1, hMatch a (by simp)], hab.2.2.2.2.1⟩

/-- Whenever `scaledSeized` agrees per-market with `haSigma G`, `applyLiquidationToAccount`
constructively satisfies `List.Forall₂ (SupplyAfter G)` for `health_after_executed_plan`. -/
theorem applyLiquidationToAccount_supplyAfter_of_eq
    {acc nextAcc : types.Account}
    {repaid : List types.RepayEntry} {scaledSeized : List types.SeizeEntry}
    {socializeBadDebt : Bool}
    {G : types.HubAssetKey × types.AccountPositionRaw → ControllerAeneas.Proofs.SzLeg}
    (hApply : applyLiquidationToAccount acc repaid scaledSeized socializeBadDebt = ok nextAcc)
    (hMatch : ∀ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      seizedScaledForKey scaledSeized e.1 = ControllerAeneas.Proofs.haSigma G e) :
    List.Forall₂ (ControllerAeneas.Proofs.SupplyAfter G)
      acc.supply_positions nextAcc.supply_positions := by
  obtain ⟨-, -, hSupRel, -, -⟩ :=
    applyLiquidationToAccount_invariants acc nextAcc repaid scaledSeized socializeBadDebt hApply
  exact forall2_supplyPostRel_to_supplyAfter hSupRel hMatch

/-- Helper lemma: `is_socializable_bad_debt` returning `ok b` satisfies the exact bad-debt
threshold iff `b = true ↔ postCol < postDebt ∧ postCol ≤ 5 * 10^18`. -/
private theorem is_socializable_bad_debt_ok_iff (debt coll : math.fp.Wad) (b : Bool)
    (h : positions.liquidation.curve.is_socializable_bad_debt debt coll = ok b) :
    b = true ↔ (coll.val < debt.val ∧ coll.val ≤ 5 * 10^18) :=
  ControllerAeneas.Proofs.pl_spec_ok (ControllerAeneas.Proofs.is_socializable_bad_debt_spec debt coll) h

/-! ## 3. Stateful Liquidation Envelopes & Full Liquidation Invariant Chain -/

section LiquidationFlows

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

/-- Shared post-planning commit state produced by `liquidateCommitCore`. -/
structure LiquidationCommitOutput where
  midAccount : types.Account
  postTotals : risk.totals.AccountRiskTotals
  socializeBadDebt : Bool
  nextAccount : types.Account
  ctxAfterTotals : context.Context

/-- Shared 7-step liquidation commit tail (account mutation, post-liquidation risk totals,
bad-debt check, SAC transfer, persistent `Account` write, and `"liquidate"` event). -/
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
  let e4 ← HostBridge.emitEvent e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed eventUsd.bv)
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
        [⟨e1.ctx.contractId, [.symbol "liquidate".toUTF8],
          .int128 .signed eventUsd.bv, false, true⟩] := by
  unfold liquidateCommitCore at hCore
  obtain ⟨midAcc, hMid, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨⟨postT, ctx2⟩, _, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨soc, hSoc, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨nextAcc, hNext, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e2, h2, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e3, h3, hCore⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  obtain ⟨e4, h4, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hCore
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hOwn, hSpoke, hSupRel, hDebtSocT, hDebtSocF⟩ :=
    applyLiquidationToAccount_invariants account nextAcc repaid seized soc hNext
  have hSocIff := is_socializable_bad_debt_ok_iff postT.total_debt postT.total_collateral soc hSoc
  have hGet3 := HostBridge.storageGet_after_set h3
    (accountCodec_roundtrip_of_handlesFit (applyLiquidationToAccount_preserves_handlesFit hHandles hNext))
  have hGet4 : HostBridge.storageGet e4 .persistent accountCodec accountId = ok (some nextAcc) := by
    rw [HostBridge.storageGet_after_emitEvent h4, hGet3]
  have hCtx2 := HostBridge.sacTransfer_preserves_ctx h2
  have hCtx3 := HostBridge.storageSet_preserves_ctx h3
  obtain ⟨hEvCtx, hEvStore⟩ := HostBridge.emitEvent_preserves_ctx_and_store h4
  obtain ⟨next', hEv, hList⟩ := HostBridge.emitEvent_appends e3 [.symbol "liquidate".toUTF8]
    (.int128 .signed eventUsd.bv)
  rw [hEv] at h4; simp only [ok.injEq] at h4; subst h4
  have hSacPres3 : ∀ owner : Auth.ContractId,
      e3.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) =
        e2.state.store (e1.ctx.storage.slot .persistent (SacContractBalance.key owner)) := fun owner =>
    HostBridge.storageSet_preserves_other_slots h3 _ (by
      rw [hCtx2]; exact (accountCodec_slot_ne_sac_slot e1.ctx.storage accountId owner).symm)
  refine ⟨by rw [hEvCtx, hCtx3, hCtx2], hMid, e2, h2,
    ⟨hGet4, hOwn, hSpoke, hSupRel, hSocIff, hDebtSocT, fun hF => (hDebtSocF hF).1⟩,
    fun owner => by rw [hEvStore, hSacPres3 owner],
    fun slot hNonTemp hNonSac hNonAcc => ?_,
    ⟨e3.state.events.toList, by rw [hList, hCtx3, hCtx2]⟩⟩
  rw [hEvStore,
    HostBridge.storageSet_preserves_other_slots h3 slot (by rw [hCtx2]; exact hNonAcc),
    HostBridge.sacTransfer_preserves_persistent_other_slots h2 slot hNonTemp hNonSac]

/-- Request for the plan-based liquidation envelope: contains ONLY pre-state inputs
(`accountId`, `account`, `payments`, `ctx`, `repayAsset`); both the SAC transfer amount and the
persisted post-liquidation `Account` are derived constructively inside `liquidatePlanFlow`. -/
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

/-- If `plan.repayment.repaid` contains ANY entry whose asset differs from `req.repayAsset`
(an unsettled multi-asset repayment leg), `liquidatePlanFlow` fails before applying any account
mutation or SAC transfer, and `HostBridge.runAtomic` restores `env` completely. -/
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
  have hFail := deriveRepayTransferAmount_unsettled_asset_fail
    plan.repayment.repaid req.repayAsset hUnsettled
  simp [liquidatePlanFlow, hAuth, hPlan, hFail, Result.fail_eq_vis]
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
    -- Derived transfer amount covers EVERY entry in `out.plan.repayment.repaid` (no unsettled assets)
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
    -- Persisted account read back from storage equals the constructively derived post-liquidation account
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
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments
      req.ctx ctx1 plan' hkeys hPlan
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨_, _, _, _, hAccPost, _, hIsol, hEv⟩ := liquidateCommitCore_spec hHandles hCore
  have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
  refine ⟨hSeized, hNodup,
    ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, fun e he => ⟨hAllAsset e he, hAllPos e he⟩, hAmtWit⟩,
    hAccPost, fun slot hNonTemp hNonSac hNonAcc => ?_, by simpa [hCtx1] using hEv⟩
  rw [hIsol slot hNonTemp (by simpa [hCtx1] using hNonSac) (by simpa [hCtx1] using hNonAcc)]
  exact HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNonTemp

/-- Request for the full stateful liquidation execution envelope mirroring
`contracts/controller/src/positions/liquidation/mod.rs::process_liquidation`:
auth → `build_liquidation_plan` (including `LiquidationCurve::from_config`,
`normalize_repayment_plan`, `calculate_seized_collateral`, `LiquidationPlan::validate`) →
`deriveRepayTransferAmount` (exact positive SAC transfer derived from `plan.repayment.repaid`) →
`scale_seizures_to_received` (INV-LIQ-03 underdelivery scaling) →
`applyLiquidationToAccount` (constructive supply/debt mutation) →
`calculate_account_risk_totals` + `is_socializable_bad_debt` (INV-LIQ-04) →
SAC repayment transfer (`HostBridge.sacTransfer`) →
persistent `Account` storage update (`HostBridge.storageSet`) →
`"liquidate"` event (`HostBridge.emitEvent`).
Contains ZERO unconstrained `nextAccount` or `repayTransferAmount` fields. -/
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

/-- Unauthorized liquidator rolls back the entire `EnvState` under `HostBridge.runAtomic`. -/
theorem liquidateExecutionFlow_unauthorized_rollback (liquidator : SourceAccountAuth.Account)
    (poolAddr : StellarAsset.Address) (env : EnvState) (req : LiquidationExecutionRequest)
    (noSigned : env.state.signedAuthorization = none)
    (nonempty : env.state.auth.frames ≠ []) (wrong : liquidator ≠ env.state.auth.source) :
    HostBridge.runAtomic (liquidateExecutionFlow (.account liquidator) poolAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [liquidateExecutionFlow, HostBridge.requireAuth_source_wrong_account noSigned nonempty wrong]

/-- Any failure inside `build_liquidation_plan` (e.g., healthy account, empty debt, or
failed `LiquidationPlan::validate`) after `requireAuth` rolls back the entire `EnvState`
under `HostBridge.runAtomic`. -/
theorem liquidateExecutionFlow_plan_fail_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env e1 : EnvState)
    (req : LiquidationExecutionRequest) (err : Error)
    (hAuth : HostBridge.requireAuth env liquidator = ok e1)
    (hFail : positions.liquidation.plan.build_liquidation_plan () req.account req.payments req.ctx =
      .fail err) :
    HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req = (.fail err, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  unfold liquidateExecutionFlow
  rw [hAuth, bind_ok, hFail]
  simp only [Result.fail_eq_vis, Std.bind_vis]
  congr 1; funext x; exact PEmpty.elim x

/-- Any failure inside `deriveRepayTransferAmount` (e.g., empty repayment, non-positive entry, or
unsettled multi-asset entry not matching `req.repayAsset`) rolls back the entire `EnvState`
under `HostBridge.runAtomic`. -/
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

/-- If `plan.repayment.repaid` contains ANY entry whose asset differs from `req.repayAsset`
(an unsettled multi-asset repayment leg), `liquidateExecutionFlow` fails before scaling seizures,
mutating the account, or executing the SAC transfer, and `HostBridge.runAtomic` restores `env`
completely. -/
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

/-- Helper: proportional underdelivery scaling preserves the per-position seizure cap
(`0 ≤ scaled_seized ≤ held`) and distinctness of seized markets (`Nodup`). -/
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
  have hKeysEq : scaled.map (fun y => y.hub_asset) = seized.map (fun x => x.hub_asset) := by
    clear hSeized hNodup
    induction hScaled with
    | nil => rfl
    | cons hab _ ih => simp [hab.1, ih]
  refine ⟨?_, by rw [hKeysEq]; exact hNodup⟩
  intro y hy
  obtain ⟨x, hx, hxy⟩ := ControllerAeneas.Proofs.rp_forall2_mem_right hScaled y hy
  obtain ⟨pos, hMap, hPos0, hPosLe⟩ := hSeized x hx
  have hBounds := ControllerAeneas.Proofs.floor_ratio_le x.scaled_amount.val num den
    hPos0.le hNum hLt.le (by omega) hxy.2.2.2.2.1
  exact ⟨pos, by rw [hxy.1]; exact hMap, hBounds.1, le_trans hBounds.2 hPosLe⟩

/-- Shared host-level postcondition for `liquidateExecutionFlow`:
derived single-asset transfer completeness, SAC balance conservation (`SacBalanceVal` / `BalanceValue`),
persisted `Account` read-back & constructive derivation invariants, third-party & persistent storage
isolation, and `"liquidate"` event integrity. -/
def LiquidationHostPost
    (lId pId : Auth.ContractId) (env next : EnvState)
    (req : LiquidationExecutionRequest) (out : LiquidationExecutionOutput)
    (lBefore pBefore : SacContractBalance.BalanceValue) : Prop :=
  -- Derived transfer amount bound, completeness & provenance (every repaid leg settles via `req.repayAsset`)
  (out.transferAmount =
      (out.plan.repayment.repaid : List types.RepayEntry).foldl
        (fun acc e => acc + e.amount.val) 0 ∧
    out.transferAmount = ControllerAeneas.Proofs.amtSum out.plan.repayment.repaid ∧
    out.transferAmount = plannedRepayAmountForAsset out.plan.repayment.repaid req.repayAsset ∧
    0 < out.transferAmount ∧ out.transferAmount ≤ lBefore.amount ∧
    (∀ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
    ∃ e ∈ (out.plan.repayment.repaid : List types.RepayEntry),
      e.hub_asset.asset = req.repayAsset ∧ 0 < e.amount.val) ∧
  -- SAC balance conservation
  (∃ lAfter pAfter : SacContractBalance.BalanceValue,
    SacContractBalance.read next.ctx.storage next.state.store lId = .ok (some lAfter) ∧
    SacContractBalance.read next.ctx.storage next.state.store pId = .ok (some pAfter) ∧
    lAfter.amount = lBefore.amount - out.transferAmount ∧
    pAfter.amount = pBefore.amount + out.transferAmount ∧
    lAfter.amount + pAfter.amount = lBefore.amount + pBefore.amount) ∧
  -- Persisted account read-back & constructive derivation invariants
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
  -- Third-party SAC & unrelated storage isolation
  (∀ other : Auth.ContractId, other ≠ lId → other ≠ pId →
    next.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
      env.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other))) ∧
  (∀ slot, slot.durability ≠ .temporary →
    (∀ owner, slot ≠ env.ctx.storage.slot .persistent (SacContractBalance.key owner)) →
    slot ≠ env.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) →
    next.state.store slot = env.state.store slot) ∧
  -- `"liquidate"` event integrity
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
      lAfter.amount = lBefore.amount - amt ∧
      pAfter.amount = pBefore.amount + amt ∧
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
      .ok (some { lBefore with amount := lBefore.amount - amt }) := by
    refine SacContractBalance.read_of_valueAt_encode hLiveL ?_ hFitsL
    simpa [Storage.valueAt, hRcOther _ (SacConservation.sacSlot_ne_of_ne hNe env.ctx.storage)] using hValL
  rw [← hRcStore] at hRecL hRecP
  dsimp only at hRL' hRP'
  cases hRL'.symm.trans hRecL; cases hRP'.symm.trans hRecP
  obtain ⟨hLA, hPA⟩ := hDiff hNe
  refine ⟨hAmt0, hAmtLe, ⟨_, _, hRecL, hRecP, hLA, hPA, hCons⟩, fun other hNeL hNeP => ?_⟩
  change received.store _ = env.state.store _
  rw [hRcStore, hRcOther _ (SacConservation.sacSlot_ne_of_ne hNeP _),
    hSpOther _ (SacConservation.sacSlot_ne_of_ne hNeL _), hLiveSlot other]

/-- **Host SAC balance conservation, derived transfer & persisted account read-back across
`liquidateExecutionFlow`.** -/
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
  simp only [ok.injEq, Prod.mk.injEq] at hRet
  obtain ⟨rfl, rfl⟩ := hRet
  obtain ⟨hAmtFold, hAmtSum, hAmtEq, hAmtPos, hAllAsset, hAllPos, hAmtWit⟩ :=
    deriveRepayTransferAmount_spec plan'.repayment.repaid req.repayAsset tAmt hAmt
  obtain ⟨hNextCtx, _, e2, h2, hAccPost, hPresSac, hIsol, hEv⟩ :=
    liquidateCommitCore_spec hHandles hCore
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
    ⟨lAfter, pAfter, ?_, ?_, hLAmt, hPAmt, hCons⟩,
    hAccPost, ?_, ?_, by simpa [hCtx1] using hEv⟩
  · rw [hNextCtx, hCtx1, SacContractBalance.read_congr_slot (by simpa [hCtx1] using hPresSac lId)]
    simpa [hCtx2, hCtx1] using hReadL2
  · rw [hNextCtx, hCtx1, SacContractBalance.read_congr_slot (by simpa [hCtx1] using hPresSac pId)]
    simpa [hCtx2, hCtx1] using hReadP2
  · intro other hNeL hNeP
    have hPresOther : e4.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        e2.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) := by
      simpa [hCtx1] using hPresSac other
    rw [hPresOther]
    have hThird2' : e2.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) =
        e1.state.store (env.ctx.storage.slot .persistent (SacContractBalance.key other)) := by
      simpa [hCtx1] using hThird2 other hNeL hNeP
    exact hThird2'.trans (hAuthNT other)
  · intro slot hNonTemp hNonSac hNonAcc
    rw [hIsol slot hNonTemp (by simpa [hCtx1] using hNonSac) (by simpa [hCtx1] using hNonAcc)]
    exact HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNonTemp

/-- **Full Liquidation Invariant Chain (Master Composition Theorem).**
Composes all six protocol and host-level liquidation invariants end-to-end over the
Aeneas-extracted `ControllerAeneas` code and `SorobanLeanAeneas.HostBridge`:
1. **Repayment conservation** (`normalize_repayment_plan`): `kept + refunded = offered`,
   `repay_usd = usdSum repaid`, `0 ≤ repay_usd ≤ Σ legUsd`, and `NormalizedRepaymentPlan::validate`
   passes.
2. **Per-position seizure cap & validation** (`build_liquidation_plan`, `INV-LIQ-02`):
   `0 < seized ≤ held` per seized supply leg, distinct seized markets (`Nodup`), and
   `LiquidationPlan::validate` passes (`SeizeEntryValid` + `credited_shares` succeeds).
3. **Underdelivery proportional scaling** (`underdelivery_scales_seizures`, `INV-LIQ-03`):
   `received_usd ≤ planned_usd`, full receipt preserves seizures, short receipt scales every entry
   by `⌊· * received / planned⌋` (`ScaledEntry`), and scaled seizures stay within held collateral
   (`0 ≤ scaled_seized ≤ held`, `Nodup`).
4. **Post-liquidation health-factor preservation** (`health_after_executed_plan`):
   pre- and post-liquidation `calculate_account_risk_totals` on `req.account` and the
   constructively derived `out.midAccount` return `pre` and `post` satisfying the HF-preservation
   inequality, with `SupplyAfter` derived directly from `applyLiquidationToAccount`.
5. **Bad-debt socialization threshold** (`check_bad_debt_after_liquidation`, `INV-LIQ-04`):
   exact 3-way dispatch on empty debt (account cleanup only) vs
   `post.total_collateral < post.total_debt ∧ post.total_collateral ≤ 5 WAD` (bad-debt cleanup)
   vs no-op, aligned with `out.socializeBadDebt`.
6. **Host SAC token balance conservation, complete single-asset repayment settlement, persisted
   account read-back, storage isolation & event integrity**:
   every entry in `out.plan.repayment.repaid` matches `req.repayAsset` with strictly positive
   amount and `out.transferAmount` equals the exact sum of ALL repaid entries (`foldl` / `amtSum`,
   with no unsettled asset debt burned),
   `lAfter.amount + pAfter.amount = lBefore.amount + pBefore`,
   `HostBridge.storageGet next .persistent accountCodec req.accountId = ok (some out.nextAccount)`
   where `out.nextAccount` is the exact derived post-liquidation account, third-party SAC balances
   and unrelated non-temporary storage slots are untouched, and `"liquidate"` event is emitted with
   `inSuccessfulCall = true`. -/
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
  -- (1) Repayment conservation + NormalizedRepaymentPlan::validate
  have hRepSpec := ControllerAeneas.Proofs.pl_spec_ok
    (ControllerAeneas.Proofs.repayment_plan_spec () req.account req.payments snap bb curve req.ctx
      P hagg hok htrim hlen hfit hd hwu hrep) hnorm
  obtain ⟨hNormVal, hNorm0, hNormSum⟩ :=
    ControllerAeneas.Proofs.normalized_repayment_plan_validate_of_normalize () req.account
      req.payments snap bb curve req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
  -- (2) Per-position seizure cap (INV-LIQ-02) + LiquidationPlan::validate
  obtain ⟨hSeized, hNodup⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held () req.account req.payments
      req.ctx ctx1 plan' hSupKeys hPlan
  obtain ⟨hPlanVal, hPlanSum, hSeizeValid⟩ :=
    ControllerAeneas.Proofs.build_liquidation_plan_valid () req.account req.payments
      req.ctx ctx1 plan' hPlan
  -- (3) Underdelivery scaling (INV-LIQ-03)
  have hPlanSumL : plan'.repayment.repay_usd.val =
      ControllerAeneas.Proofs.lsum (fun e : types.RepayEntry => e.usd_wad.val)
        plan'.repayment.repaid := hPlanSum
  obtain ⟨hRcvLe, hUnderSpec⟩ :=
    ControllerAeneas.Proofs.underdelivery_scales_seizures () liqAddr req.account
      plan'.repayment.repaid plan'.seized hApplyOk req.receivedUsd plan'.repayment.repay_usd
      hRcv hPlanSumL hSzOk
  obtain ⟨hFullScale, hShortScale⟩ := ControllerAeneas.Proofs.pl_spec_ok hUnderSpec hScale
  have hScaledBounded :
      (∀ y ∈ (scaled' : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        ControllerAeneas.Proofs.mapLookup req.account.supply_positions y.hub_asset = some pos ∧
        0 ≤ y.scaled_amount.val ∧ y.scaled_amount.val ≤ pos.scaled_amount.val) ∧
      ((scaled' : List types.SeizeEntry).map (fun y => y.hub_asset)).Nodup := by
    by_cases hlt : req.receivedUsd.val < plan'.repayment.repay_usd.val
    · have hRcv0 : 0 ≤ req.receivedUsd.val := by
        rw [hRcv]
        exact (ControllerAeneas.Proofs.legRecv_le_planned liqAddr req.account
          plan'.repayment.repaid hApplyOk).1
      exact scaled_seizures_le_held req.account plan'.seized scaled'
        req.receivedUsd.val plan'.repayment.repay_usd.val hRcv0 hlt hSeized hNodup
        (hShortScale hlt)
    · have hEq : scaled' = plan'.seized := hFullScale (by omega)
      rw [hEq]
      exact ⟨fun y hy => by
        obtain ⟨pos, hm, h0, hle⟩ := hSeized y hy
        exact ⟨pos, hm, h0.le, hle⟩, hNodup⟩
  -- (4) Derive `SupplyAfter` constructively from `applyLiquidationToAccount`, then prove
  --     post-liquidation health factor + (5) Bad-debt threshold (INV-LIQ-04)
  have hsup := applyLiquidationToAccount_supplyAfter_of_eq hMid hSzMatch
  obtain ⟨pre, post, hPre, hPost, hHf⟩ :=
    ControllerAeneas.Proofs.health_after_executed_plan () req.account req.payments snap bb curve
      req.ctx P hagg hok htrim hlen hfit hd hwu hrep normRes hnorm
      core.midAccount.supply_positions core.midAccount.borrow_positions
      hDebtKeys hs hb hsfit hbfit hs' hb' hsfit' hbfit' hb0 hbB hsa hlegs hsup hdebt hdl hD hC hcap
  have hBadDebt := ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq () req.ctx accIdU64
    core.midAccount post
  exact ⟨⟨hRepSpec.2.1, hNormVal, hNorm0, hNormSum⟩,
    ⟨hSeized, hNodup, hPlanVal, hSeizeValid⟩,
    ⟨hRcvLe, hFullScale, hShortScale, hScaledBounded.1, hScaledBounded.2⟩,
    ⟨pre, post, hPre, hPost, hHf, hBadDebt⟩,
    hHost⟩

end LiquidationFlows

/-! ## 4. Non-Vacuity Witnesses (Host + Controller Arithmetic) -/

section NonVacuity

set_option maxRecDepth 20000

/-- Non-vacuity witness for liquidation seizure bounds over `ControllerAeneas`
(`ControllerAeneas.Proofs.seized_le_held_nonvacuous`). -/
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

/-- Non-vacuity witness for underdelivery proportional scaling (`INV-LIQ-03`) and the
bad-debt socialization threshold (`INV-LIQ-04`):
1. Receiving 50 USD against 100 USD planned halves `exValidSeizeEntry`'s seized shares
   from `105 * 10^27` to `525 * 10^26` (`< 105 * 10^27`).
2. With remaining debt (`10 WAD`), collateral `4 WAD ≤ 5 WAD` triggers
   `execute_bad_debt_cleanup`, while collateral `6 WAD > 5 WAD` is a no-op (`ok exCtx`). -/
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
        simp [ControllerAeneas.Proofs.exValidSeizeEntry, ControllerAeneas.Proofs.exFeed,
          ControllerAeneas.Proofs.exIndex]
    have hSpec := ControllerAeneas.Proofs.scale_seizures_to_received_spec ()
      [ControllerAeneas.Proofs.exValidSeizeEntry]
      50000000000000000000#i128 100000000000000000000#i128
      (by decide) (fun _ e he => by simp at he; subst he; exact hOk)
    obtain ⟨scaled, hScale, -, hForall⟩ := ControllerAeneas.Proofs.spec_imp_eq_ok hSpec
    rcases hForall ⟨by decide, by decide⟩ with _ | ⟨hHead, _ | _⟩
    rename_i e'
    have hExact : FixedPoint.Spec.IsFloor
        (ControllerAeneas.Proofs.exValidSeizeEntry.scaled_amount.val *
          (50000000000000000000#i128 : Std.I128).val)
        (100000000000000000000#i128 : Std.I128).val (525 * 10^26) := by
      unfold FixedPoint.Spec.IsFloor; simp [ControllerAeneas.Proofs.exValidSeizeEntry]
    have hEq := FixedPoint.Spec.IsFloor.unique (by decide) hHead.2.2.2.2.1 hExact
    exact ⟨[e'], e', hScale, rfl, hHead.1, hEq, by rw [hEq]; simp [ControllerAeneas.Proofs.exValidSeizeEntry]⟩
  · dsimp only
    constructor <;> rw [ControllerAeneas.Proofs.check_bad_debt_after_liquidation_eq] <;> simp

/-- Concrete host non-vacuity witness over `HostBridge`:
constructs a concrete `EnvState` with distinct contracts `lId = 1#256`, `pId = 2#256`
holding SAC balances `1000` and `500` and a live `.stellarAsset` TTL entry, and concretely
executes:
1. authorized `HostBridge.requireAuth` on `lId` and `StellarAsset.extend` on the SAC contract,
2. unauthorized rollback via `HostBridge.runAtomic` on wrong liquidator `5#256 ≠ 0#256`,
3. `HostBridge.storageSet` + `HostBridge.storageGet` round-trip of `exAcc` via `accountCodec`,
4. `HostBridge.emitEvent` appending `"liquidate"` (`inSuccessfulCall = true`), and
5. `SacContractBalance.read` showing both contract balances (`1000` and `500`) are valid,
   readable, and preserved across account storage updates and event emission. -/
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
  have hSlotNeLP := SacConservation.sacSlot_ne_of_ne hNeLP.symm storageCtx
  have hInitL : initStore (storageCtx.slot .persistent (SacContractBalance.key lId)) =
      some ⟨SacContractBalance.encode lInit, some 1000000⟩ := by simp [initStore, Storage.Context.slot]
  have hInitP : initStore (storageCtx.slot .persistent (SacContractBalance.key pId)) =
      some ⟨SacContractBalance.encode pInit, some 1000000⟩ := by
    have h1 : storageCtx.slot .persistent (SacContractBalance.key pId) ≠
        storageCtx.slot .instance SacMetadata.assetKey := by simp [Storage.Context.slot]
    have h2 : storageCtx.slot .persistent (SacContractBalance.key pId) ≠
        storageCtx.slot .instance SacMetadata.metadataKey := by simp [Storage.Context.slot]
    simp [initStore, h1, h2, hSlotNeLP]
  have hReadL0 := ConcreteWitness.sacBalanceRead_at (fun _ => rfl)
    (by simp [SacContractBalance.Fits, lInit]) hInitL
  have hReadP0 := ConcreteWitness.sacBalanceRead_at (fun _ => rfl)
    (by simp [SacContractBalance.Fits, pInit]) hInitP
  have hAuthOk := ConcreteWitness.requireAuth_direct_invoker env lId rfl rfl (by decide) rfl
  have hExtEq : StellarAsset.extend env.ctx env.state = .ok env.state :=
    ConcreteWitness.sacExtend_at_ttl (tok := sacId) (ttl := 1000000)
      rfl (fun _ => rfl) (by simp [env, ctx])
      (by simp [env, initTtl, ttlCtx, Storage.Context.slot, ContractTtl.slot])
      (fun cid ref => by simp [env, initStore, storageCtx, Storage.Context.slot, SacContractBalance.key])
      (fun ref => by simp [env, initTtl, ttlCtx, Storage.Context.slot, ContractTtl.slot])
  have hRollback := liquidateExecutionFlow_unauthorized_rollback 5#256 (.contract pId) env dummyReq
    rfl (by simp [env, initAuth]) (by decide)
  obtain ⟨hSet, hSetCtx, _, _, _, hSetEv, _⟩ :=
    ConcreteWitness.storageSet_ok env .persistent accountCodec 7 ControllerAeneas.Proofs.exAcc (fun _ => rfl)
  have hFitEx : AccountHandlesFit ControllerAeneas.Proofs.exAcc := by
    refine ⟨by simp [ControllerAeneas.Proofs.exAcc], fun p hp => ?_, fun p hp => by
      simp [ControllerAeneas.Proofs.exAcc] at hp⟩
    simp [ControllerAeneas.Proofs.exAcc, ControllerAeneas.Proofs.exKey] at hp; rcases hp with rfl; norm_num
  have hGet := HostBridge.storageGet_after_set hSet (accountCodec_roundtrip_of_handlesFit hFitEx)
  obtain ⟨e3, hEmit, hEvList⟩ := HostBridge.emitEvent_appends _ [.symbol "liquidate".toUTF8]
    (.int128 .signed (250#i128).bv)
  obtain ⟨hEvCtx, hEvStore⟩ := HostBridge.emitEvent_preserves_ctx_and_store hEmit
  have hRead3 : ∀ id v, SacContractBalance.read env.ctx.storage env.state.store id = .ok (some v) →
      SacContractBalance.read e3.ctx.storage e3.state.store id = .ok (some v) := fun id _ hR => by
    rw [hEvCtx, hSetCtx, hEvStore, SacContractBalance.read_congr_slot
      (HostBridge.storageSet_preserves_other_slots hSet _ (accountCodec_slot_ne_sac_slot env.ctx.storage 7 id).symm)]
    exact hR
  exact ⟨env.state, _, e3, hNeLP, hAuthOk, hExtEq, hRollback, hSet, hGet, hEmit,
    by rw [hEvList, hSetEv, hSetCtx]; rfl, hRead3 lId lInit hReadL0, hRead3 pId pInit hReadP0⟩

/-- Concrete non-vacuity witness for `deriveRepayTransferAmount` and `applyLiquidationToAccount`:
on a two-market account (`exKey` + untouched market `exKey2`):
1. `deriveRepayTransferAmount [exRepayEntry] exKey.asset` returns `ok (10^9)` (matching
   `exRepayEntry.amount.val`, strictly positive), while both an unmatched asset `999` and a mixed
   multi-asset plan `[exRepayEntry, exRepayEntry2]` (containing unsettled asset `exKey2.asset`)
   fail cleanly with `fail .assertionFailure`.
2. `applyLiquidationToAccount acc [exRepayEntry] [exValidSeizeEntry] false` succeeds and:
   - preserves `owner` and `spoke_id`,
   - reduces `exKey` supply shares from `10^30` to `895 * 10^27` (`10^30 - 105 * 10^27`),
   - leaves the un-seized supply market `exKey2` literally unchanged (`5 * 10^29`),
   - reduces `exKey` debt shares from `2 * 10^29` to `10^29` (exact `computeDebtBurn`), and
   - leaves the un-repaid debt market `exKey2` literally unchanged (`3 * 10^29`).
3. `applyLiquidationToAccount acc [exRepayEntry] [exValidSeizeEntry] true` clears residual
   `borrow_positions = []` while keeping `owner`, `spoke_id`, and `supply_positions` identical.
4. `AccountHandlesFit` and `accountCodec_roundtrip` hold on both derived accounts. -/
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
    simp only [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq,
      List.filter_cons, List.filter_nil, ↓reduceIte, List.map_cons, List.map_nil, List.sum_cons,
      List.sum_nil, add_zero, ControllerAeneas.Proofs.exPos]
    norm_num; rw [hTrySup]
  have hSupPos2 : applySupplyPos [ControllerAeneas.Proofs.exValidSeizeEntry] (exKey2, exPos2) =
      ok (exKey2, exPos2) := by
    unfold applySupplyPos
    simp only [seizedScaledForKey, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyNe,
      List.filter_cons, List.filter_nil, Bool.false_eq_true, ↓reduceIte, List.map_nil,
      List.sum_nil, exPos2]
    norm_num
  have hSupApply : applySupplySeizures acc.supply_positions [ControllerAeneas.Proofs.exValidSeizeEntry] =
      ok [(ControllerAeneas.Proofs.exKey,
            { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }),
          (exKey2, exPos2)] := by
    have hAll : ([ControllerAeneas.Proofs.exValidSeizeEntry].all (fun s =>
        decide (0 ≤ s.scaled_amount.val) &&
        acc.supply_positions.any (fun e => hubAssetKeyBEq e.1 s.hub_asset))) = true := by
      simp [acc, ControllerAeneas.Proofs.exValidSeizeEntry, hKeyEq]
    unfold applySupplySeizures
    rw [hAll]
    simp only [↓reduceIte, acc, resultMapM, hSupPos1, hSupPos2, bind_ok]
  have hDebtPos1 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry]
      (ControllerAeneas.Proofs.exKey, exDebt1) =
      ok (ControllerAeneas.Proofs.exKey, { scaled_amount := 100000000000000000000000000000#i128 }) := by
    unfold applyDebtPos
    have hBurn : computeDebtBurn (200000000000000000000000000000 : Int)
        (1000000000000000000000000000 : Int) 7 (1000000000 : Int) = 100000000000000000000000000000 := by
      unfold computeDebtBurn ControllerAeneas.Proofs.clD; norm_num
    simp only [ControllerAeneas.Proofs.exRepayEntry, hKeyEq, List.filter_cons, List.filter_nil,
      ↓reduceIte, exDebt1, ControllerAeneas.Proofs.exIndex, ControllerAeneas.Proofs.exFeed,
      List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, add_zero]
    norm_num; rw [hBurn]; norm_num; rw [hTryDebt]
  have hDebtPos2 : applyDebtPos [ControllerAeneas.Proofs.exRepayEntry] (exKey2, exDebt2) =
      ok (exKey2, exDebt2) := by
    unfold applyDebtPos
    simp only [ControllerAeneas.Proofs.exRepayEntry, hKeyNe, List.filter_cons, List.filter_nil,
      Bool.false_eq_true, ↓reduceIte, exDebt2]
    norm_num
  have hDebtApply : applyDebtRepayments acc.borrow_positions [ControllerAeneas.Proofs.exRepayEntry] =
      ok [(ControllerAeneas.Proofs.exKey, { scaled_amount := 100000000000000000000000000000#i128 }),
          (exKey2, exDebt2)] := by
    have hAll : ([ControllerAeneas.Proofs.exRepayEntry].all (fun r =>
        decide (0 ≤ r.amount.val) &&
        acc.borrow_positions.any (fun e => hubAssetKeyBEq e.1 r.hub_asset))) = true := by
      simp [acc, ControllerAeneas.Proofs.exRepayEntry, hKeyEq]
    unfold applyDebtRepayments
    rw [hAll]
    simp only [↓reduceIte, acc, resultMapM, hDebtPos1, hDebtPos2, bind_ok]
  let midAcc : types.Account :=
    { owner := acc.owner, spoke_id := acc.spoke_id,
      supply_positions := [(ControllerAeneas.Proofs.exKey,
          { ControllerAeneas.Proofs.exPos with scaled_amount := 895000000000000000000000000000#i128 }),
        (exKey2, exPos2)],
      borrow_positions := [(ControllerAeneas.Proofs.exKey,
          { scaled_amount := 100000000000000000000000000000#i128 }), (exKey2, exDebt2)] }
  let socAcc : types.Account := { midAcc with borrow_positions := [] }
  have hMid : applyLiquidationToAccount acc
      [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] false = ok midAcc := by
    simp [applyLiquidationToAccount, hSupApply, hDebtApply, midAcc]
  have hSoc : applyLiquidationToAccount acc
      [ControllerAeneas.Proofs.exRepayEntry] [ControllerAeneas.Proofs.exValidSeizeEntry] true = ok socAcc := by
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

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
