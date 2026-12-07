import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.SacConservation
import SorobanLeanAeneas.ConcreteWitness
import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.HealthAfterPlan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Validate
import ControllerAeneas.Proofs.NegativeAndCredit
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

/-! ## 5. Negative / Zero / `i128::MIN` / Overflow Input Rejection & Rollback -/

section NegativeAndOverflowRollback

/-- Any `HostBridge.runAtomic` call whose body can never return `ok _` preserves `env`
completely and never returns `ok`. -/
theorem runAtomic_not_ok_rolls_back {α β : Type _}
    {fn : EnvState → α → Result (β × EnvState)} {env : EnvState} {arg : α}
    (hFail : ∀ r, fn env arg ≠ ok r) :
    (HostBridge.runAtomic fn env arg).2 = env ∧
    ∀ v, (HostBridge.runAtomic fn env arg).1 ≠ ok v := by
  unfold HostBridge.runAtomic
  cases hFn : fn env arg with
  | ret p => exact absurd hFn (hFail p)
  | vis e k =>
    cases e with
    | fail err => simp [Result.match.vis]
  | div => simp [Result.match.div]

/-- Empty, zero, negative, or `i128::MIN` payments in `liquidatePlanFlow` are rejected by
`build_liquidation_plan` and rolled back atomically. -/
theorem liquidatePlanFlow_empty_or_nonpos_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hBad : (req.payments : List _) = [] ∨ ∃ p ∈ (req.payments : List _), p.2.val ≤ 0) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidatePlanFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨planCtx, hPlan, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  exact ControllerAeneas.Proofs.build_liquidation_plan_empty_or_nonpos_fail
    () req.account req.payments req.ctx hBad planCtx hPlan

/-- `i128::MIN` payments in `liquidatePlanFlow` are rejected and rolled back atomically. -/
theorem liquidatePlanFlow_i128_min_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hMin : ∃ p ∈ (req.payments : List _), p.2.val = -2^127) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v :=
  liquidatePlanFlow_empty_or_nonpos_rolls_back liquidator poolAddr env req
    (Or.inr (let ⟨p, hp, hval⟩ := hMin; ⟨p, hp, by omega⟩))

/-- Per-asset payment sum overflow (`≥ 2^127`) in `liquidatePlanFlow` is rejected and rolled
back atomically. -/
theorem liquidatePlanFlow_overflow_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationPlanRequest)
    (hOverflow : ∃ k, ControllerAeneas.Proofs.keyPaymentSum req.payments k ≥ 2^127) :
    (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidatePlanFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidatePlanFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨planCtx, hPlan, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  exact ControllerAeneas.Proofs.build_liquidation_plan_overflow_fail
    () req.account req.payments req.ctx hOverflow planCtx hPlan

/-- Empty, zero, negative, or `i128::MIN` payments in `liquidateExecutionFlow` are rejected by
`build_liquidation_plan` and rolled back atomically. -/
theorem liquidateExecutionFlow_empty_or_nonpos_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hBad : (req.payments : List _) = [] ∨ ∃ p ∈ (req.payments : List _), p.2.val ≤ 0) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateExecutionFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨planCtx, hPlan, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  exact ControllerAeneas.Proofs.build_liquidation_plan_empty_or_nonpos_fail
    () req.account req.payments req.ctx hBad planCtx hPlan

/-- `i128::MIN` payments in `liquidateExecutionFlow` are rejected and rolled back atomically. -/
theorem liquidateExecutionFlow_i128_min_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hMin : ∃ p ∈ (req.payments : List _), p.2.val = -2^127) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v :=
  liquidateExecutionFlow_empty_or_nonpos_rolls_back liquidator poolAddr env req
    (Or.inr (let ⟨p, hp, hval⟩ := hMin; ⟨p, hp, by omega⟩))

/-- Per-asset payment sum overflow (`≥ 2^127`) in `liquidateExecutionFlow` is rejected and rolled
back atomically. -/
theorem liquidateExecutionFlow_overflow_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : LiquidationExecutionRequest)
    (hOverflow : ∃ k, ControllerAeneas.Proofs.keyPaymentSum req.payments k ≥ 2^127) :
    (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateExecutionFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateExecutionFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨planCtx, hPlan, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  exact ControllerAeneas.Proofs.build_liquidation_plan_overflow_fail
    () req.account req.payments req.ctx hOverflow planCtx hPlan

end NegativeAndOverflowRollback

/-! ## 6. `SeizeMode::Credit` Conservation, Same-Spoke Usage, & Full-Close Overpayment Refunds -/

section CreditAndFullClose

/-- Persistent spoke-usage state (`contracts/controller/src/spoke_usage.rs`). -/
structure SpokeUsageState where
  suppliedScaled : Std.I128
  borrowedScaled : Std.I128
  deriving DecidableEq

/-- Persistent storage codec for spoke usage keyed by `(spokeId, HubAssetKey)`. -/
def spokeUsageCodec :
    Storage.Codec (Nat × types.HubAssetKey) RuntimeVal SpokeUsageState RuntimeVal HostError where
  encodeKey k := .vector
    [ .symbol "SpokeUsage".toUTF8, .u32 (BitVec.ofNat 32 k.1),
      .u32 k.2.hub_id.bv, .u64 (BitVec.ofNat 64 k.2.asset) ]
  encodeValue u := .vector [.int128 .signed u.suppliedScaled.bv, .int128 .signed u.borrowedScaled.bv]
  decodeValue
    | .vector [.int128 .signed sup, .int128 .signed bor] =>
      .ok { suppliedScaled := ⟨sup⟩, borrowedScaled := ⟨bor⟩ }
    | _ => .error HostError.unexpectedType

theorem spokeUsageCodec_roundtrip (u : SpokeUsageState) :
    spokeUsageCodec.decodeValue (spokeUsageCodec.encodeValue u) = .ok u := by
  rcases u with ⟨sup, bor⟩
  rfl

theorem spokeUsageCodec_key_ne_accountCodec_key (sk : Nat × types.HubAssetKey) (accId : Nat) :
    spokeUsageCodec.encodeKey sk ≠ accountCodec.encodeKey accId := by
  intro h; simp [spokeUsageCodec, accountCodec] at h

theorem spokeUsageCodec_key_ne_sac_key (sk : Nat × types.HubAssetKey) (owner : Auth.ContractId) :
    spokeUsageCodec.encodeKey sk ≠ SacContractBalance.key owner := by
  intro h; simp [spokeUsageCodec, SacContractBalance.key] at h

theorem spokeUsageCodec_slot_ne_account_slot (ctx : LedgerState.StorageContext)
    (sk : Nat × types.HubAssetKey) (accId : Nat) :
    ctx.slot .persistent (spokeUsageCodec.encodeKey sk) ≠
      ctx.slot .persistent (accountCodec.encodeKey accId) := by
  intro h
  exact spokeUsageCodec_key_ne_accountCodec_key sk accId (by
    simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) h)

theorem spokeUsageCodec_slot_ne_sac_slot (ctx : LedgerState.StorageContext)
    (sk : Nat × types.HubAssetKey) (owner : Auth.ContractId) :
    ctx.slot .persistent (spokeUsageCodec.encodeKey sk) ≠
      ctx.slot .persistent (SacContractBalance.key owner) := by
  intro h
  exact spokeUsageCodec_key_ne_sac_key sk owner (by
    simpa [SorobanLean.Host.Storage.Context.slot] using congrArg (·.key) h)

/-- Single-leg share split in `SeizeMode::Credit` (`apply_liquidation_share_credit`): returns
`(debited, credited, feeAbsorbed)` computed directly by Aeneas-extracted `split_seized_shares`. -/
def creditSplitForEntry (e : types.SeizeEntry) : Result (Int × Int × Int) := do
  let (fee, liq) ← positions.liquidation.math.split_seized_shares ()
    e.scaled_amount e.bonus_scaled e.liquidation_fees
  ok (e.scaled_amount.val, liq.val, fee.val)

/-- Recursive helper updating an existing supply market `k` by `+liqShares`, preserving all risk stamps. -/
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
    else
      ok (p :: rest)

/-- Converts a basis-point scalar (`math.fp.Bps = Std.I128`) into a `Std.U32` when in `[0, 2^32)`. -/
def bpsToU32 (b : math.fp.Bps) : Option Std.U32 :=
  if 0 ≤ b.val ∧ b.val < 2^32 then some ⟨BitVec.ofNat 32 b.val.toNat⟩ else none

/-- Initializes a new supply position on the credit receiver from the market's `AssetConfig`
(never importing the liquidated account's risk stamps). -/
def initNewReceiverPos (liqShares : Int) (listingCfg : types.AssetConfig) :
    Option types.AccountPositionRaw :=
  match IScalar.tryMkOpt .I128 liqShares,
      bpsToU32 listingCfg.liquidation_threshold,
      bpsToU32 listingCfg.liquidation_bonus,
      bpsToU32 listingCfg.loan_to_value,
      bpsToU32 listingCfg.liquidation_fees with
  | some nextScaled, some lt, some lb, some ltv, some lf =>
    some { scaled_amount := nextScaled,
           liquidation_threshold := lt,
           liquidation_bonus := lb,
           loan_to_value := ltv,
           liquidation_fees := lf }
  | _, _, _, _, _ => none

/-- Credits `liqShares` into a receiver's supply positions, preserving existing risk stamps if the
market already exists on `receiver` or initializing from `listingCfg` otherwise (never importing
the liquidated account's risk stamps). -/
def creditReceiverSupplyEntry (sups : List (types.HubAssetKey × types.AccountPositionRaw))
    (k : types.HubAssetKey) (liqShares : Int) (listingCfg : types.AssetConfig) :
    Result (List (types.HubAssetKey × types.AccountPositionRaw)) := do
  if liqShares < 0 then
    fail .assertionFailure
  else if liqShares = 0 then
    ok sups
  else
    match sups.find? (fun p => hubAssetKeyBEq p.1 k) with
    | some _ => creditExistingSup k liqShares sups
    | none =>
      match initNewReceiverPos liqShares listingCfg with
      | some newPos => ok (sups ++ [(k, newPos)])
      | none => fail .integerOverflow

/-- Applies `scaledSeized` to `receiver.supply_positions` and updates same-spoke usage by `-fee`
(`-S + (S - fee) = -fee`), preserving `receiver`'s own risk stamps and returning `(nextReceiver,
[(k, debited, credited, fee)], envAfterUsage)`. -/
def applyCreditSeizuresLoop (spokeId : Std.U32)
    (listingCfgOf : types.HubAssetKey → types.AssetConfig) :
    List types.SeizeEntry → types.Account → EnvState →
    Result (types.Account × List (types.HubAssetKey × Int × Int × Int) × EnvState)
  | [], recAcc, e => ok (recAcc, [], e)
  | s :: rest, recAcc, e => do
    let (deb, cred, fee) ← creditSplitForEntry s
    let nextSups ← creditReceiverSupplyEntry recAcc.supply_positions s.hub_asset cred
      (listingCfgOf s.hub_asset)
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

/-- Request for `SeizeMode::Credit` liquidation (`contracts/controller/src/positions/liquidation/mod.rs`
and `apply.rs::apply_liquidation_share_credit`). -/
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

/-- Stateful `SeizeMode::Credit` liquidation flow:
1. Authorizes `liquidator` (`requireAuth`) and enforces `receiverId ≠ accountId` (self-credit
   rejection), `receiver.spoke_id = account.spoke_id` (same-spoke gate), and `receiverAuthorized`.
2. Plans and scales seizures (`build_liquidation_plan`, `deriveRepayTransferAmount`,
   `scale_seizures_to_received`).
3. Mutates liquidated `account` (`applyLiquidationToAccount`) and credits `receiver` with
   `split_seized_shares` (`debited = credited + fee`), updating same-spoke supply usage by `-fee`.
4. Transfers ONLY debt repayment `transferAmount` to `poolAddr` (zero collateral cash outflow),
   persists `nextAccount` and `nextReceiver`, and emits `"liquidate"`. -/
noncomputable def liquidateCreditFlow (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest) :
    Result (CreditLiquidationOutput × EnvState) := do
  let e1 ← HostBridge.requireAuth env liquidator
  if req.receiverId = req.accountId then fail .assertionFailure
  else if req.receiver.spoke_id ≠ req.account.spoke_id then fail .assertionFailure
  else if !req.receiverAuthorized then fail .panic
  else do
    let (plan, ctx1) ← positions.liquidation.plan.build_liquidation_plan ()
      req.account req.payments req.ctx
    let transferAmount ← deriveRepayTransferAmount plan.repayment.repaid req.repayAsset
    let scaledSeized ← positions.liquidation.math.scale_seizures_to_received ()
      plan.seized req.receivedUsd plan.repayment.repay_usd
    let midAccount ← applyLiquidationToAccount req.account plan.repayment.repaid scaledSeized false
    let (postTotals, _) ← risk.totals.calculate_account_risk_totals () ctx1
      midAccount.supply_positions midAccount.borrow_positions
    let socializeBadDebt ← positions.liquidation.curve.is_socializable_bad_debt
      postTotals.total_debt postTotals.total_collateral
    let nextAccount ← applyLiquidationToAccount req.account plan.repayment.repaid
      scaledSeized socializeBadDebt
    let (nextReceiver, splits, e2) ← applyCreditSeizuresLoop req.account.spoke_id req.listingCfgOf
      scaledSeized req.receiver e1
    let e3 ← HostBridge.sacTransfer e2 liquidator poolAddr transferAmount
    let e4 ← HostBridge.storageSet e3 .persistent accountCodec req.accountId nextAccount
    let e5 ← HostBridge.storageSet e4 .persistent accountCodec req.receiverId nextReceiver
    let e6 ← HostBridge.emitEvent e5 [.symbol "liquidate".toUTF8]
      (.int128 .signed req.receivedUsd.bv)
    ok ({ plan, scaledSeized, splits, transferAmount, nextAccount, nextReceiver }, e6)

theorem liquidateCreditFlow_self_credit_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest)
    (hSelf : req.receiverId = req.accountId) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateCreditFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  simp [hSelf, Result.fail_eq_vis] at hr

theorem liquidateCreditFlow_spoke_mismatch_rolls_back (liquidator poolAddr : StellarAsset.Address)
    (env : EnvState) (req : CreditLiquidationRequest)
    (hMismatch : req.receiver.spoke_id ≠ req.account.spoke_id) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateCreditFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  by_cases hSelf : req.receiverId = req.accountId
  · simp [hSelf, Result.fail_eq_vis] at hr
  · simp [hSelf, hMismatch, Result.fail_eq_vis] at hr

theorem liquidateCreditFlow_receiver_unauthorized_rolls_back
    (liquidator poolAddr : StellarAsset.Address) (env : EnvState) (req : CreditLiquidationRequest)
    (hUnauth : req.receiverAuthorized = false) :
    (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).2 = env ∧
    ∀ v, (HostBridge.runAtomic (liquidateCreditFlow liquidator poolAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateCreditFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  by_cases hSelf : req.receiverId = req.accountId
  · simp [hSelf, Result.fail_eq_vis] at hr
  · by_cases hMis : req.receiver.spoke_id ≠ req.account.spoke_id
    · simp [hSelf, hMis, Result.fail_eq_vis] at hr
    · simp [hSelf, hMis, hUnauth, Result.fail_eq_vis] at hr

private theorem creditExistingSup_preserves
    (k : types.HubAssetKey) (liqShares : Int) :
    ∀ (sups sups' : List (types.HubAssetKey × types.AccountPositionRaw)),
      creditExistingSup k liqShares sups = ok sups' →
      ((∀ k' pos, (k', pos) ∈ sups →
        ∃ pos', (k', pos') ∈ sups' ∧
          (k' = k → pos'.scaled_amount.val = pos.scaled_amount.val + liqShares) ∧
          pos'.liquidation_threshold = pos.liquidation_threshold ∧
          pos'.liquidation_bonus = pos.liquidation_bonus ∧
          pos'.loan_to_value = pos.loan_to_value ∧
          pos'.liquidation_fees = pos.liquidation_fees) ∧
      ((∀ p ∈ sups', p.1.asset < 2^64) ↔ (∀ p ∈ sups, p.1.asset < 2^64))) := by
  intro sups
  induction sups with
  | nil =>
    intro sups' h
    simp only [creditExistingSup, ok.injEq] at h; subst h
    exact ⟨fun _ _ hMem => by simp at hMem, ⟨fun h _ hp => by simp at hp, fun h _ hp => by simp at hp⟩⟩
  | cons p ps ih =>
    intro sups' h
    unfold creditExistingSup at h
    obtain ⟨rest, hRest, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨ihPres, ihFit⟩ := ih rest hRest
    by_cases hEq : hubAssetKeyBEq p.1 k = true
    · simp only [hEq, ↓reduceIte] at h
      have hMk := IScalar.tryMkOpt_eq IScalarTy.I128 (p.2.scaled_amount.val + liqShares)
      cases hOpt : IScalar.tryMkOpt IScalarTy.I128 (p.2.scaled_amount.val + liqShares) with
      | none => simp [hOpt, Result.fail_eq_vis] at h
      | some nextScaled =>
        rw [hOpt] at hMk h
        simp only [ok.injEq] at h; subst h
        refine ⟨fun k' pos hMem => ?_, ?_⟩
        · rcases List.mem_cons.mp hMem with hHd | hTl
          · cases hHd
            exact ⟨{ pos with scaled_amount := nextScaled }, List.mem_cons_self,
              fun _ => hMk.1, rfl, rfl, rfl, rfl⟩
          · obtain ⟨pos', hIn, hSc, h1, h2, h3, h4⟩ := ihPres k' pos hTl
            exact ⟨pos', List.mem_cons_of_mem _ hIn, hSc, h1, h2, h3, h4⟩
        · constructor
          · intro hAll q hq
            rcases List.mem_cons.mp hq with hEqQ | hqTl
            · rw [hEqQ]; exact hAll (p.1, { p.2 with scaled_amount := nextScaled }) List.mem_cons_self
            · exact (ihFit.mp (fun x hx => hAll x (List.mem_cons_of_mem _ hx))) q hqTl
          · intro hAll q hq
            rcases List.mem_cons.mp hq with hEqQ | hqTl
            · rw [hEqQ]; exact hAll p List.mem_cons_self
            · exact (ihFit.mpr (fun x hx => hAll x (List.mem_cons_of_mem _ hx))) q hqTl
    · simp only [hEq, Bool.false_eq_true, ↓reduceIte, ok.injEq] at h; subst h
      refine ⟨fun k' pos hMem => ?_, ?_⟩
      · rcases List.mem_cons.mp hMem with hHd | hTl
        · cases hHd
          have hNe : k' ≠ k := fun hK => by
            subst hK
            exact hEq ((hubAssetKeyBEq_eq_true_iff k' k').mpr rfl)
          exact ⟨pos, List.mem_cons_self, fun hK => absurd hK hNe, rfl, rfl, rfl, rfl⟩
        · obtain ⟨pos', hIn, hSc, h1, h2, h3, h4⟩ := ihPres k' pos hTl
          exact ⟨pos', List.mem_cons_of_mem _ hIn, hSc, h1, h2, h3, h4⟩
      · constructor
        · intro hAll q hq
          rcases List.mem_cons.mp hq with hEqQ | hqTl
          · rw [hEqQ]; exact hAll p List.mem_cons_self
          · exact (ihFit.mp (fun x hx => hAll x (List.mem_cons_of_mem _ hx))) q hqTl
        · intro hAll q hq
          rcases List.mem_cons.mp hq with hEqQ | hqTl
          · rw [hEqQ]; exact hAll p List.mem_cons_self
          · exact (ihFit.mpr (fun x hx => hAll x (List.mem_cons_of_mem _ hx))) q hqTl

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
      intro k' pos hMem; exact ⟨pos, hMem, rfl, rfl, rfl, rfl⟩
    · simp only [hZero, ↓reduceIte] at h
      cases hf : sups.find? (fun p => hubAssetKeyBEq p.1 k) with
      | some p =>
        rw [hf] at h; dsimp only at h
        intro k' pos hMem
        obtain ⟨pos', hIn, _, h1, h2, h3, h4⟩ :=
          (creditExistingSup_preserves k liqShares sups sups' h).1 k' pos hMem
        exact ⟨pos', hIn, h1, h2, h3, h4⟩
      | none =>
        rw [hf] at h; dsimp only at h
        cases hInit : initNewReceiverPos liqShares cfg with
        | none => simp [hInit, Result.fail_eq_vis] at h
        | some newPos =>
          simp only [hInit, ok.injEq] at h; subst h
          intro k' pos hMem
          exact ⟨pos, List.mem_append_left _ hMem, rfl, rfl, rfl, rfl⟩

/-- Total protocol fee shares absorbed for hub asset `k` across credit-mode splits. -/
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
          intro p hp
          rcases List.mem_append.mp hp with hp0 | hp1
          · exact hSups p hp0
          · simp only [List.mem_singleton] at hp1; subst hp1; exact hk
      | some _ =>
        rw [hFind] at h; dsimp only at h
        exact (creditExistingSup_preserves k liqShares sups sups' h).2.mpr hSups

private theorem scale_seizures_to_received_hub_assets
    (seized scaled : List types.SeizeEntry) (rcvUsd repUsd : math.fp.Wad)
    (h : positions.liquidation.math.scale_seizures_to_received () seized rcvUsd repUsd = ok scaled) :
    ∀ y ∈ scaled, ∃ x ∈ seized, y.hub_asset = x.hub_asset := by
  unfold positions.liquidation.math.scale_seizures_to_received at h
  rw [ControllerAeneas.Proofs.wad_le] at h
  simp only [bind_ok] at h
  by_cases hPlanNonPos : repUsd.val ≤ (math.fp.Wad.ZERO : Std.I128).val
  · simp only [hPlanNonPos, decide_true, ↓reduceIte,
      aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone, ok.injEq] at h
    subst h; intro y hy; exact ⟨y, hy, rfl⟩
  · simp only [hPlanNonPos, decide_false, Bool.false_eq_true, ↓reduceIte,
      ControllerAeneas.Proofs.wad_ge, bind_ok] at h
    by_cases hGe : repUsd.val ≤ rcvUsd.val
    · simp only [hGe, decide_true, ↓reduceIte,
        aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone, ok.injEq] at h
      subst h; intro y hy; exact ⟨y, hy, rfl⟩
    · simp only [hGe, decide_false, Bool.false_eq_true, ↓reduceIte,
        aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, bind_ok] at h
      have hLoopInv : ∀ (l acc : List types.SeizeEntry),
          (∀ y ∈ acc, ∃ x ∈ seized, y.hub_asset = x.hub_asset) →
          (∀ x ∈ l, x ∈ seized) →
          positions.liquidation.math.scale_seizures_to_received_loop l () rcvUsd repUsd acc = ok scaled →
          ∀ y ∈ scaled, ∃ x ∈ seized, y.hub_asset = x.hub_asset := by
        intro l
        induction l with
        | nil =>
          intro acc hAcc _ hL
          rw [ControllerAeneas.Proofs.scale_loop_nil, ok.injEq] at hL
          subst hL; exact hAcc
        | cons x rest ih =>
          intro acc hAcc hSub hL
          rw [ControllerAeneas.Proofs.scale_loop_cons] at hL
          obtain ⟨e', hScaleE, hL⟩ := ControllerAeneas.Proofs.pl_bind_ok hL
          have hHakEq : e'.hub_asset = x.hub_asset := by
            unfold ControllerAeneas.Proofs.scaleEntry at hScaleE
            obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            obtain ⟨_, _, hScaleE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            obtain ⟨_, _, hRetE⟩ := ControllerAeneas.Proofs.pl_bind_ok hScaleE
            simp only [ok.injEq] at hRetE
            rw [← hRetE]
          refine ih (acc ++ [e']) ?_ (fun z hz => hSub z (List.mem_cons_of_mem _ hz)) hL
          intro y hy
          rcases List.mem_append.mp hy with hy0 | hy1
          · exact hAcc y hy0
          · simp only [List.mem_singleton] at hy1; subst hy1
            exact ⟨x, hSub x List.mem_cons_self, hHakEq⟩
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
  intro l
  induction l with
  | nil =>
    intro _ recAcc recAcc' e e' splits h
    simp only [applyCreditSeizuresLoop, ok.injEq, Prod.mk.injEq] at h
    rcases h with ⟨rfl, rfl, rfl⟩
    refine ⟨rfl, rfl, rfl, rfl, fun hFit => hFit, fun _ pos hp => ⟨pos, hp, rfl, rfl, rfl, rfl⟩,
      rfl, fun _ ht => by simp at ht,
      fun _ _ _ => rfl, fun _ _ _ => rfl, fun k u0 _ hu0 => ⟨u0, hu0, by simp [creditFeeForKey], rfl⟩⟩
  | cons s rest ih =>
    intro hSKeys recAcc recAcc' e e' splits h
    have hSAsset : s.hub_asset.asset < 2^64 := hSKeys s List.mem_cons_self
    have hRestAssets : ∀ z ∈ rest, z.hub_asset.asset < 2^64 :=
      fun z hz => hSKeys z (List.mem_cons_of_mem _ hz)
    unfold applyCreditSeizuresLoop at h
    obtain ⟨⟨deb, cred, fee⟩, hSplit, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    unfold creditSplitForEntry at hSplit
    obtain ⟨⟨feeR, liqR⟩, hSplitRaw, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hSplit
    simp at hRet
    rcases hRet with ⟨rfl, rfl, rfl⟩
    obtain ⟨hCons, hFee0, _, hLiq0, _, _, _, _⟩ :=
      ControllerAeneas.Proofs.split_seized_shares_ok_conservation ()
        s.scaled_amount s.bonus_scaled feeR liqR s.liquidation_fees hSplitRaw
    obtain ⟨nextSups, hNextSups, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨e1, he1, h⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    obtain ⟨⟨recFinal, splitsRest, eFinal⟩, hRest, hRet2⟩ := ControllerAeneas.Proofs.pl_bind_ok h
    simp at hRet2
    rcases hRet2 with ⟨rfl, rfl, rfl⟩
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
            u1.suppliedScaled.val =
              u0.suppliedScaled.val - (if hubAssetKeyBEq s.hub_asset k then feeR.val else 0) ∧
            u1.borrowedScaled = u0.borrowedScaled) := by
      by_cases hF0 : feeR.val = 0
      · simp only [hF0, ↓reduceIte, ok.injEq] at he1; subst he1
        refine ⟨rfl, fun _ _ _ => rfl, fun _ _ _ => rfl, fun k u0 _ hu0 => ⟨u0, hu0, ?_, rfl⟩⟩
        split <;> omega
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
            rw [hOpt] at hMk he1
            simp only at he1
            have hCtx1 := HostBridge.storageSet_preserves_ctx he1
            have hOtherGet : ∀ k', k'.asset < 2^64 → k' ≠ s.hub_asset →
                HostBridge.storageGet e1 .persistent spokeUsageCodec (spokeId.val, k') =
                  HostBridge.storageGet e .persistent spokeUsageCodec (spokeId.val, k') := by
              intro k' hkFit hk'
              have hSlotNe : e.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (spokeId.val, k')) ≠
                  e.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (spokeId.val, s.hub_asset)) := by
                intro hEq
                rcases hSH : s.hub_asset with ⟨sh, sa⟩
                rcases hKK : k' with ⟨kh, ka⟩
                have hK := congrArg (·.key) hEq
                rw [hSH, hKK] at hK
                have hA1 : ka < 2^64 := by simpa [hKK] using hkFit
                have hA2 : sa < 2^64 := by simpa [hSH] using hSAsset
                simp [SorobanLean.Host.Storage.Context.slot, spokeUsageCodec] at hK
                apply hk'
                rw [hSH, hKK]
                simp only [types.HubAssetKey.mk.injEq]
                have hHubEq : kh = sh := UScalar.eq_of_val_eq (congrArg BitVec.toNat hK.1)
                have hAssetVal : BitVec.toNat (BitVec.ofNat 64 ka) = BitVec.toNat (BitVec.ofNat 64 sa) :=
                  congrArg BitVec.toNat hK.2
                simp only [BitVec.toNat_ofNat] at hAssetVal
                rw [Nat.mod_eq_of_lt hA1, Nat.mod_eq_of_lt hA2] at hAssetVal
                exact ⟨hHubEq, hAssetVal⟩
              exact HostBridge.storageGet_congr_slot (by rw [hCtx1])
                (HostBridge.storageSet_preserves_other_slots he1 _ hSlotNe)
            refine ⟨hCtx1, hOtherGet,
              fun slot _ hNe => HostBridge.storageSet_preserves_other_slots he1 slot hNe,
              fun k u0 hkFit hu0 => ?_⟩
            by_cases hkEq : k = s.hub_asset
            · subst hkEq
              rw [hGet] at hu0; simp only [ok.injEq] at hu0; subst hu0
              have hSelf : hubAssetKeyBEq s.hub_asset s.hub_asset = true :=
                (hubAssetKeyBEq_eq_true_iff _ _).mpr rfl
              refine ⟨{ u0 with suppliedScaled := ns }, HostBridge.storageGet_after_set he1
                (spokeUsageCodec_roundtrip _), by simp [hSelf, hMk.1], rfl⟩
            · have hBeqF : hubAssetKeyBEq s.hub_asset k = false := by
                cases hb : hubAssetKeyBEq s.hub_asset k with
                | false => rfl
                | true => exact absurd ((hubAssetKeyBEq_eq_true_iff _ _).mp hb).symm hkEq
              refine ⟨u0, (hOtherGet k hkFit hkEq).symm ▸ hu0, by simp [hBeqF], rfl⟩
        · rw [ite_eq_right hPosSup] at he1
          simp [Result.fail_eq_vis] at he1
    obtain ⟨hCtxRest, hRecOwn, hRecSpoke, hRecBor, hRecFit, hRecStamps, hMapRest, hSplitRest, hGetRest, hStoreRest, hUsageRest⟩ :=
      ih hRestAssets { recAcc with supply_positions := nextSups } recFinal e1 eFinal splitsRest hRest
    refine ⟨hCtxRest.trans he1Props.1, hRecOwn, hRecSpoke, hRecBor, ?_, ?_, by simp [hMapRest],
      fun t ht => ?_, fun k hkFit hk => ?_, fun slot hNonTemp hNonSpoke => ?_, fun k u0 hkFit hu0 => ?_⟩
    · intro hFit
      apply hRecFit
      exact ⟨hFit.1, creditReceiverSupplyEntry_preserves_asset_fits recAcc.supply_positions nextSups
        s.hub_asset liqR.val (listingCfgOf s.hub_asset) hNextSups hFit.2.1 hSAsset, hFit.2.2⟩
    · intro k pos hMem
      obtain ⟨pos1, h1, st1a, st1b, st1c, st1d⟩ :=
        creditReceiverSupplyEntry_preserves_stamps recAcc.supply_positions nextSups
          s.hub_asset liqR.val (listingCfgOf s.hub_asset) hNextSups k pos hMem
      obtain ⟨pos2, h2, st2a, st2b, st2c, st2d⟩ := hRecStamps k pos1 h1
      exact ⟨pos2, h2, st2a.trans st1a, st2b.trans st1b, st2c.trans st1c, st2d.trans st1d⟩
    · rcases List.mem_cons.mp ht with rfl | htl
      · dsimp only; exact ⟨by omega, hLiq0, hFee0⟩
      · exact hSplitRest t htl
    · have hkNeS : k ≠ s.hub_asset := fun hEq => hk (by simp [hEq])
      have hkNotRest : k ∉ rest.map (·.hub_asset) := fun hMem => hk (by simp [hMem])
      rw [hGetRest k hkFit hkNotRest, he1Props.2.1 k hkFit hkNeS]
    · rw [hStoreRest slot hNonTemp (fun k => by rw [he1Props.1]; exact hNonSpoke k),
        he1Props.2.2.1 slot hNonTemp (hNonSpoke s.hub_asset)]
    · obtain ⟨u1, hu1, hu1Sup, hu1Bor⟩ := he1Props.2.2.2 k u0 hkFit hu0
      obtain ⟨u2, hu2, hu2Sup, hu2Bor⟩ := hUsageRest k u1 hkFit hu1
      refine ⟨u2, hu2, ?_, hu2Bor.trans hu1Bor⟩
      have hFeeCons : creditFeeForKey ((s.hub_asset, s.scaled_amount.val, liqR.val, feeR.val) :: splitsRest) k =
          (if hubAssetKeyBEq s.hub_asset k then feeR.val else 0) + creditFeeForKey splitsRest k := by
        unfold creditFeeForKey
        cases hb : hubAssetKeyBEq s.hub_asset k <;> simp [hb]
      rw [hFeeCons, hu2Sup, hu1Sup]
      omega

/-- **Main `SeizeMode::Credit` invariant theorem (`liquidateCreditFlow_spec`):**
1. Self-credit is impossible (`receiverId ≠ accountId`), receiver stays in the same spoke
   (`nextReceiver.spoke_id = req.account.spoke_id`), and `liquidator` is authorized.
2. **Share conservation**: every split `(k, deb, cred, fee) ∈ out.splits` produced by
   Aeneas-extracted `split_seized_shares` satisfies `deb = cred + fee` with `0 ≤ cred` and `0 ≤ fee`.
3. **Same-spoke usage delta (`-fee`)**: for every hub asset `k` with initial spoke usage `u0`,
   the post-credit spoke usage `u1` satisfies `u1.suppliedScaled = u0.suppliedScaled - creditFeeForKey out.splits k`
   and leaves `borrowedScaled` unchanged.
4. **Disjoint persistence & SAC conservation**: only the debt repayment `out.transferAmount` is
   transferred from `liquidator` to `poolAddr` (no collateral cash leaves `poolAddr`), both
   `out.nextAccount` and `out.nextReceiver` round-trip via `HostBridge.storageGet`, and all
   unrelated persistent slots are preserved. -/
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
      by_cases hAuth : req.receiverAuthorized = false
      · simp [hAuth, Result.fail_eq_vis] at hFlow
      cases hRA : req.receiverAuthorized with
      | false => exact absurd hRA hAuth
      | true =>
        simp only [hRA, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hFlow
        obtain ⟨⟨plan', ctx1⟩, hPlan, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨tAmt, hAmt, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨scaled, hScale, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨midAcc, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨⟨postT, _⟩, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨soc, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨nextAcc, hNextAcc, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨⟨nextRec, splits, e2⟩, hLoop, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e3, h3, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e4, h4, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e5, h5, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e6, h6, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        simp only [ok.injEq, Prod.mk.injEq] at hRet
        rcases hRet with ⟨rfl, rfl⟩
        have hSpokeEq : req.receiver.spoke_id = req.account.spoke_id := by
          by_contra hNe; exact hMis hNe
        obtain ⟨hOwnAcc, hSpokeAcc, _, _, _⟩ :=
          applyLiquidationToAccount_invariants req.account nextAcc plan'.repayment.repaid scaled soc hNextAcc
        have hSeizedAssetFit : ∀ s ∈ (scaled : List types.SeizeEntry), s.hub_asset.asset < 2^64 := by
          intro s hs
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
              rw [← hEqK, ← hLk]
              exact List.mem_of_find?_eq_some hF
          rw [hHak]
          exact hFitAcc.2.1 (x.hub_asset, pos) hMemSup
        obtain ⟨hCtx2, _, hRecSpoke, _, hRecFitFn, hRecStamps, _, hSplits, _, hStore2, hUsage2⟩ :=
          applyCreditSeizuresLoop_spec req.account.spoke_id req.listingCfgOf
            scaled hSeizedAssetFit req.receiver nextRec e1 e2 splits hLoop
        have hFitNextAcc : AccountHandlesFit nextAcc :=
          applyLiquidationToAccount_preserves_handlesFit hFitAcc hNextAcc
        have hFitNextRec : AccountHandlesFit nextRec := hRecFitFn hFitRec
        have hAmtPos := (deriveRepayTransferAmount_spec _ _ _ hAmt).2.2.2.1
        have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
        have hCtx3 := HostBridge.sacTransfer_preserves_ctx h3
        have hCtx4 := HostBridge.storageSet_preserves_ctx h4
        have hCtx5 := HostBridge.storageSet_preserves_ctx h5
        obtain ⟨hCtx6, hStore6⟩ := HostBridge.emitEvent_preserves_ctx_and_store h6
        have hCtxAll : e6.ctx = env.ctx := by rw [hCtx6, hCtx5, hCtx4, hCtx3, hCtx2, hCtx1]
        have hAccRecSlotNe : e4.ctx.storage.slot .persistent (accountCodec.encodeKey req.accountId) ≠
            e4.ctx.storage.slot .persistent (accountCodec.encodeKey req.receiverId) := by
          intro hEq
          have hK := congrArg (·.key) hEq
          simp [SorobanLean.Host.Storage.Context.slot, accountCodec] at hK
          have hVal := congrArg BitVec.toNat hK
          simp only [BitVec.toNat_ofNat, Nat.mod_eq_of_lt hAccIdFit, Nat.mod_eq_of_lt hRecIdFit] at hVal
          exact hSelf hVal.symm
        have hGetAcc4 := HostBridge.storageGet_after_set h4 (accountCodec_roundtrip_of_handlesFit hFitNextAcc)
        have hGetAcc5 : HostBridge.storageGet e5 .persistent accountCodec req.accountId = ok (some nextAcc) := by
          rw [HostBridge.storageGet_congr_slot (by rw [hCtx5])
            (HostBridge.storageSet_preserves_other_slots h5 _ hAccRecSlotNe), hGetAcc4]
        have hGetAcc6 : HostBridge.storageGet e6 .persistent accountCodec req.accountId = ok (some nextAcc) := by
          rw [HostBridge.storageGet_after_emitEvent h6, hGetAcc5]
        have hGetRec5 := HostBridge.storageGet_after_set h5 (accountCodec_roundtrip_of_handlesFit hFitNextRec)
        have hGetRec6 : HostBridge.storageGet e6 .persistent accountCodec req.receiverId = ok (some nextRec) := by
          rw [HostBridge.storageGet_after_emitEvent h6, hGetRec5]
        have hUsage6 : ∀ k u0, k.asset < 2^64 → HostBridge.storageGet env .persistent spokeUsageCodec
            (req.account.spoke_id.val, k) = ok (some u0) →
            ∃ u1, HostBridge.storageGet e6 .persistent spokeUsageCodec
              (req.account.spoke_id.val, k) = ok (some u1) ∧
              u1.suppliedScaled.val = u0.suppliedScaled.val - creditFeeForKey splits k ∧
              u1.borrowedScaled = u0.borrowedScaled := by
          intro k u0 hkFit hu0
          have hu1 : HostBridge.storageGet e1 .persistent spokeUsageCodec (req.account.spoke_id.val, k) = ok (some u0) := by
            rw [HostBridge.storageGet_congr_slot (by rw [hCtx1])
              (HostBridge.requireAuth_preserves_non_temp_slots h1 _ (by simp [Storage.Context.slot])), hu0]
          obtain ⟨u2, hu2, hSup2, hBor2⟩ := hUsage2 k u0 hkFit hu1
          refine ⟨u2, ?_, hSup2, hBor2⟩
          have hSlotNeSac : ∀ owner,
              e2.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (req.account.spoke_id.val, k)) ≠
                e2.ctx.storage.slot .persistent (SacContractBalance.key owner) :=
            fun owner => spokeUsageCodec_slot_ne_sac_slot e2.ctx.storage (req.account.spoke_id.val, k) owner
          have hSlotNeAcc : ∀ id,
              e2.ctx.storage.slot .persistent (spokeUsageCodec.encodeKey (req.account.spoke_id.val, k)) ≠
                e2.ctx.storage.slot .persistent (accountCodec.encodeKey id) :=
            fun id => spokeUsageCodec_slot_ne_account_slot e2.ctx.storage (req.account.spoke_id.val, k) id
          have hSt53 : e5.state.store (e2.ctx.storage.slot .persistent
                (spokeUsageCodec.encodeKey (req.account.spoke_id.val, k))) =
              e2.state.store (e2.ctx.storage.slot .persistent
                (spokeUsageCodec.encodeKey (req.account.spoke_id.val, k))) := by
            rw [HostBridge.storageSet_preserves_other_slots h5 _ (by rw [hCtx4, hCtx3]; exact hSlotNeAcc _),
              HostBridge.storageSet_preserves_other_slots h4 _ (by rw [hCtx3]; exact hSlotNeAcc _),
              HostBridge.sacTransfer_preserves_persistent_other_slots h3 _ (by simp [Storage.Context.slot]) hSlotNeSac]
          rw [HostBridge.storageGet_after_emitEvent h6,
            HostBridge.storageGet_congr_slot (by rw [hCtx5, hCtx4, hCtx3]) hSt53, hu2]
        refine ⟨hCtxAll, hSelf, by rw [hRecSpoke, hSpokeEq], hOwnAcc, hSpokeAcc, hRecStamps, hSplits,
          hUsage6, hGetAcc6, hGetRec6, hAmtPos, fun slot hNT hNonSac hNonSpoke hNonAcc hNonRec => ?_⟩
        rw [hStore6,
          HostBridge.storageSet_preserves_other_slots h5 slot (by rw [hCtx4, hCtx3, hCtx2, hCtx1]; exact hNonRec),
          HostBridge.storageSet_preserves_other_slots h4 slot (by rw [hCtx3, hCtx2, hCtx1]; exact hNonAcc),
          HostBridge.sacTransfer_preserves_persistent_other_slots h3 slot hNT
            (fun owner => by rw [hCtx2, hCtx1]; exact hNonSac owner),
          hStore2 slot hNT (fun k => by rw [hCtx1]; exact hNonSpoke k),
          HostBridge.requireAuth_preserves_non_temp_slots h1 slot hNT]

/-- Full-close (`offered = Some(...)`) repayment & overpayment refund flow modeling
`apply_liquidation_repayments(..., offered = Some(offers))` + `pool::ops::repay::apply`:
1. Validates `offers` via `aggregate_positive_payments` (rejecting empty, non-positive, `i128::MIN`, overflow).
2. Transfers the offered token receipt `received` from `liquidator` to `poolAddr` (`HostBridge.sacTransfer`).
3. Computes exact debt burn via `computeDebtBurn` (`0` residual debt when `actualDebt ≤ received`),
   `netRepay = min received actualDebt`, and `excessRefund = received - netRepay`.
4. Refunds `excessRefund` back from `poolAddr` to `liquidator` (`HostBridge.sacTransfer`). -/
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
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold liquidateFullCloseWithOfferFlow at hr
  obtain ⟨e1, _, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  obtain ⟨merged, hAgg, _⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  rcases hBad with hNil | hNonpos
  · rw [hNil] at hAgg
    exact ControllerAeneas.Proofs.aggregate_positive_payments_nil_fail () merged hAgg
  · exact ControllerAeneas.Proofs.aggregate_positive_payments_nonpos_fail () req.offers hNonpos merged hAgg

/-- **Full-close overpayment refund conservation & zero-debt guarantee:**
When the measured receipt covers `actualDebt` (`out.actualDebt ≤ req.receivedAmount`):
1. `out.netRepay + out.excessRefund = req.receivedAmount` and `out.excessRefund = req.receivedAmount - out.actualDebt`.
2. **Zero-debt guarantee**: `out.debtBurned = req.debtScaledBefore.val` and `out.debtScaledAfter = 0`.
3. **Exact SAC balance conservation**: `poolAddr` retains exactly `out.actualDebt`, `liquidator`
   pays exactly `out.actualDebt`, and `sacBal(pool) + sacBal(liquidator)` is strictly conserved. -/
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
    rcases p with ⟨pk, pull⟩
    simp only [hFind] at hFlow
    by_cases hDom : req.debtScaledBefore.val < 0 ∨ req.borrowIndex.val ≤ 0 ∨ req.assetDecimals.val > 18
    · simp [hDom, Result.fail_eq_vis] at hFlow
    · simp only [hDom, ↓reduceIte] at hFlow
      by_cases hRcv : req.receivedAmount ≤ 0 ∨ req.receivedAmount > pull.val
      · simp [hRcv, Result.fail_eq_vis] at hFlow
      · simp only [hRcv, ↓reduceIte] at hFlow
        obtain ⟨e2, h2, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        obtain ⟨e3, h3, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
        simp only [ok.injEq, Prod.mk.injEq] at hRet
        rcases hRet with ⟨rfl, rfl⟩
        dsimp only at hCovers ⊢
        set actualDebt := ControllerAeneas.Proofs.clD
          (req.debtScaledBefore.val * req.borrowIndex.val)
          (10^27 * 10^(27 - req.assetDecimals.val))
        have hNetEq : (if actualDebt ≤ req.receivedAmount then actualDebt else req.receivedAmount) =
            actualDebt := ite_eq_left hCovers
        have hBurnEq : computeDebtBurn req.debtScaledBefore.val req.borrowIndex.val
            req.assetDecimals.val req.receivedAmount = req.debtScaledBefore.val := by
          unfold computeDebtBurn
          rw [ite_eq_right (by omega), ite_eq_left hCovers]
        have hCtx1 := HostBridge.requireAuth_preserves_ctx h1
        have hCtx2 := HostBridge.sacTransfer_preserves_ctx h2
        have hBalL1 := SacConservation.requireAuth_preserves_sacBal h1 env.ctx.contractId lId
        have hBalP1 := SacConservation.requireAuth_preserves_sacBal h1 env.ctx.contractId pId
        obtain ⟨st2, hTr2, hSt2Eq⟩ := HostBridge.sacTransfer_elim h2
        have hEff2 := (SacConservation.stellarTransfer_contract_balance_effect hTr2).2.2 hNe
        have hStore2 : e2.state.store = st2.store := congrArg (·.state.store) hSt2Eq
        rw [← hStore2] at hEff2
        have hBalL2 : SacConservation.sacBalOf env.ctx.contractId e2.state.store lId =
            SacConservation.sacBalOf env.ctx.contractId env.state.store lId - req.receivedAmount := by
          rw [← hBalL1]; simpa [hCtx1] using hEff2.1
        have hBalP2 : SacConservation.sacBalOf env.ctx.contractId e2.state.store pId =
            SacConservation.sacBalOf env.ctx.contractId env.state.store pId + req.receivedAmount := by
          rw [← hBalP1]; simpa [hCtx1] using hEff2.2.1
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
            refine ⟨hCtx2.trans hCtx1, by rw [hBalL2, hRcvEq], by rw [hBalP2, hRcvEq]⟩
          · simp only [hEx0, ↓reduceIte] at h3
            have hCtx3 := HostBridge.sacTransfer_preserves_ctx h3
            obtain ⟨st3, hTr3, hSt3Eq⟩ := HostBridge.sacTransfer_elim h3
            have hEff3 := (SacConservation.stellarTransfer_contract_balance_effect hTr3).2.2 hNe.symm
            have hStore3 : e3.state.store = st3.store := congrArg (·.state.store) hSt3Eq
            rw [← hStore3] at hEff3
            have hBalL3 : SacConservation.sacBalOf env.ctx.contractId e3.state.store lId =
                SacConservation.sacBalOf env.ctx.contractId e2.state.store lId +
                  (req.receivedAmount - actualDebt) := by
              simpa [hCtx2, hCtx1, hExEq] using hEff3.2.1
            have hBalP3 : SacConservation.sacBalOf env.ctx.contractId e3.state.store pId =
                SacConservation.sacBalOf env.ctx.contractId e2.state.store pId -
                  (req.receivedAmount - actualDebt) := by
              simpa [hCtx2, hCtx1, hExEq] using hEff3.1
            refine ⟨hCtx3.trans (hCtx2.trans hCtx1), by rw [hBalL3, hBalL2]; omega,
              by rw [hBalP3, hBalP2]; omega⟩
        refine ⟨hCtx3AndBal.1, hNetEq, hExEq, by rw [hNetEq]; omega, by rw [hExEq]; omega,
          hBurnEq, by rw [hBurnEq]; omega, hCtx3AndBal.2.1, hCtx3AndBal.2.2,
          by rw [hCtx3AndBal.2.1, hCtx3AndBal.2.2]; omega⟩

end CreditAndFullClose

/-! ## 7. Bad-Debt Socialization, `PositionNft` Controller-Only Ops, & Delegate Safety -/

section BadDebtNftDelegates

/-- Persistent storage codecs for `PositionNft`, `DelegateGrant`, and flash-loan guard. -/
def flashLoanFlagCodec : Storage.Codec Unit RuntimeVal Bool RuntimeVal HostError where
  encodeKey _ := .vector [.symbol "FlashLoan".toUTF8]
  encodeValue b := .bool b
  decodeValue
    | .bool b => .ok b
    | _ => .error HostError.unexpectedType

def nftControllerCodec : Storage.Codec Unit RuntimeVal Auth.ContractId RuntimeVal HostError where
  encodeKey _ := .vector [.symbol "NftCtrl".toUTF8]
  encodeValue c := .contractAddress c
  decodeValue
    | .contractAddress c => .ok c
    | _ => .error HostError.unexpectedType

def nftOwnerCodec : Storage.Codec Nat RuntimeVal Auth.ContractId RuntimeVal HostError where
  encodeKey tokenId := .vector [.symbol "NftOwner".toUTF8, .u64 (BitVec.ofNat 64 tokenId)]
  encodeValue owner := .contractAddress owner
  decodeValue
    | .contractAddress owner => .ok owner
    | _ => .error HostError.unexpectedType

def nftNextIdCodec : Storage.Codec Unit RuntimeVal Nat RuntimeVal HostError where
  encodeKey _ := .vector [.symbol "NftNextId".toUTF8]
  encodeValue n := .u64 (BitVec.ofNat 64 n)
  decodeValue
    | .u64 n => .ok n.toNat
    | _ => .error HostError.unexpectedType

def nftWasmCodec : Storage.Codec Unit RuntimeVal Nat RuntimeVal HostError where
  encodeKey _ := .vector [.symbol "NftWasm".toUTF8]
  encodeValue h := .u64 (BitVec.ofNat 64 h)
  decodeValue
    | .u64 h => .ok h.toNat
    | _ => .error HostError.unexpectedType

structure DelegateGrantVal where
  grantedBy : Auth.ContractId
  delegates : List Auth.ContractId
  deriving DecidableEq

def delegateCodec : Storage.Codec Nat RuntimeVal DelegateGrantVal RuntimeVal HostError where
  encodeKey accountId := .vector [.symbol "Delegates".toUTF8, .u64 (BitVec.ofNat 64 accountId)]
  encodeValue g := .vector [.contractAddress g.grantedBy, .vector (g.delegates.map .contractAddress)]
  decodeValue
    | .vector [.contractAddress gb, .vector ds] => do
      let dels ← ds.mapM fun
        | .contractAddress d => .ok d
        | _ => .error HostError.unexpectedType
      return { grantedBy := gb, delegates := dels }
    | _ => .error HostError.unexpectedType

theorem flashLoanFlagCodec_roundtrip (b : Bool) :
    flashLoanFlagCodec.decodeValue (flashLoanFlagCodec.encodeValue b) = .ok b := by
  cases b <;> rfl

theorem nftControllerCodec_roundtrip (c : Auth.ContractId) :
    nftControllerCodec.decodeValue (nftControllerCodec.encodeValue c) = .ok c := rfl

theorem nftOwnerCodec_roundtrip (owner : Auth.ContractId) :
    nftOwnerCodec.decodeValue (nftOwnerCodec.encodeValue owner) = .ok owner := rfl

theorem nftNextIdCodec_roundtrip (n : Nat) (hn : n < 2^64) :
    nftNextIdCodec.decodeValue (nftNextIdCodec.encodeValue n) = .ok n := by
  have hLt : n < 18446744073709551616 := hn
  simp [nftNextIdCodec, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hLt]

theorem nftWasmCodec_roundtrip (h : Nat) (hh : h < 2^64) :
    nftWasmCodec.decodeValue (nftWasmCodec.encodeValue h) = .ok h := by
  have hLt : h < 18446744073709551616 := hh
  simp [nftWasmCodec, BitVec.toNat_ofNat, Nat.mod_eq_of_lt hLt]

theorem delegateCodec_roundtrip (g : DelegateGrantVal) :
    delegateCodec.decodeValue (delegateCodec.encodeValue g) = .ok g := by
  have hMap : (g.delegates.map RuntimeVal.contractAddress).mapM
      (fun v => match v with | .contractAddress d => Except.ok d | _ => Except.error HostError.unexpectedType) =
      .ok g.delegates := by
    induction g.delegates with
    | nil => rfl
    | cons d ds ih =>
      simp [List.mapM_cons, ih, Bind.bind, Except.bind, Pure.pure, Except.pure]
  rcases g with ⟨gb, ds⟩
  simp only [delegateCodec] at hMap ⊢
  rw [hMap]
  rfl

theorem nftOwnerCodec_key_ne_accountCodec_key (tokenId accountId : Nat) :
    nftOwnerCodec.encodeKey tokenId ≠ accountCodec.encodeKey accountId := by
  intro h; simp [nftOwnerCodec, accountCodec] at h
  exact absurd h.1 (by decide)

theorem nftOwnerCodec_key_ne_delegateCodec_key (tokenId accountId : Nat) :
    nftOwnerCodec.encodeKey tokenId ≠ delegateCodec.encodeKey accountId := by
  intro h; simp [nftOwnerCodec, delegateCodec] at h
  exact absurd h.1 (by decide)

theorem delegateCodec_key_ne_accountCodec_key (dId aId : Nat) :
    delegateCodec.encodeKey dId ≠ accountCodec.encodeKey aId := by
  intro h; simp [delegateCodec, accountCodec] at h
  exact absurd h.1 (by decide)

/-- `PositionNft::mint`: controller-only mint assigning sequential `tokenId ≥ 1` and setting `owner_of`. -/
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

/-- `PositionNft::burn`: controller-only burn (NO holder self-burn path exists). -/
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

/-- `PositionNft::upgrade`: controller-only upgrade. -/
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

/-- `PositionNft::transfer`: token-owner-authorized NFT transfer from `from` to `to`. -/
def positionNftTransfer (fromId toId : Auth.ContractId) (env : EnvState)
    (tokenId : Nat) : Result EnvState := do
  let e1 ← HostBridge.requireAuth env (.contract fromId)
  let optOwner ← HostBridge.storageGet e1 .persistent nftOwnerCodec tokenId
  match optOwner with
  | none => fail .panic
  | some owner =>
    if owner ≠ fromId then fail .panic
    else HostBridge.storageSet e1 .persistent nftOwnerCodec tokenId toId

/-- Controller `remove_account_and_burn_nft` gated by `cleanup_account_if_empty` (`supply = [] ∧ borrow = []`):
no account/NFT burn is possible while indebted or holding supply. -/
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
  apply HostBridge.runAtomic_fail_rolls_back
  simp [positionNftMint, hCtrl, hNonCtrl]

theorem positionNftBurn_non_controller_rolls_back (caller : StellarAsset.Address)
    (env : EnvState) (tokenId : Nat) (ctrl : Auth.ContractId)
    (hCtrl : HostBridge.storageGet env .persistent nftControllerCodec () = ok (some ctrl))
    (hNonCtrl : caller ≠ .contract ctrl) :
    HostBridge.runAtomic (positionNftBurn caller) env tokenId = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [positionNftBurn, hCtrl, hNonCtrl]

theorem positionNftUpgrade_non_controller_rolls_back (caller : StellarAsset.Address)
    (env : EnvState) (newWasmHash : Nat) (ctrl : Auth.ContractId)
    (hCtrl : HostBridge.storageGet env .persistent nftControllerCodec () = ok (some ctrl))
    (hNonCtrl : caller ≠ .contract ctrl) :
    HostBridge.runAtomic (fun e h => do let e' ← positionNftUpgrade caller e h; ok ((), e'))
      env newWasmHash = (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [positionNftUpgrade, hCtrl, hNonCtrl, Result.fail_eq_vis]
  congr 1; funext x; exact PEmpty.elim x

theorem controllerCleanupBurn_indebted_rolls_back (controllerAddr : Auth.ContractId)
    (env : EnvState) (accountId : Nat) (acc : types.Account)
    (hAcc : HostBridge.storageGet env .persistent accountCodec accountId = ok (some acc))
    (hIndebted : (acc.borrow_positions : List _) ≠ []) :
    HostBridge.runAtomic (fun e id => do let e' ← controllerCleanupAccountAndBurnNft controllerAddr e id; ok ((), e'))
      env accountId = (.fail .assertionFailure, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  rcases hBp : (acc.borrow_positions : List _) with _ | _
  · exact absurd hBp hIndebted
  · simp [controllerCleanupAccountAndBurnNft, hAcc, hBp, Result.fail_eq_vis]
    congr 1; funext x; exact PEmpty.elim x

/-- Shared cleanup tail (`bad_debt::execute_bad_debt_cleanup`): releases spoke usage, removes
account storage, burns NFT, and emits `"clean_bad_debt"`. -/
def executeBadDebtCleanupHost (controllerAddr : Auth.ContractId) (env : EnvState)
    (accountId : Nat) (_acc : types.Account) (totals : risk.totals.AccountRiskTotals) :
    Result EnvState := do
  let e1 ← HostBridge.storageRemove env .persistent accountCodec accountId
  let (_, e2) ← positionNftBurn (.contract controllerAddr) e1 accountId
  HostBridge.emitEvent e2 [.symbol "clean_bad_debt".toUTF8]
    (.vector [.u64 (BitVec.ofNat 64 accountId), .int128 .signed totals.total_debt.bv,
      .int128 .signed totals.total_collateral.bv])

/-- Request for `clean_bad_debt` and `force_socialize_bad_debt`. -/
structure BadDebtRequest where
  accountId : Nat
  ctx : context.Context

structure BadDebtOutput where
  totals : risk.totals.AccountRiskTotals
  socialized : Bool

/-- Permissionless `process_clean_bad_debt` (`contracts/controller/src/positions/liquidation/mod.rs:214-261`):
enforces caller auth, non-flash-loan guard, non-empty debt, AND `is_socializable_bad_debt`
(`total_collateral < total_debt ∧ total_collateral ≤ 5 * 10^18`). -/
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

/-- Admin-only `process_force_socialize_bad_debt` (`contracts/controller/src/positions/liquidation/mod.rs:264-267`):
enforces admin auth, non-flash-loan guard, non-empty debt, and strict insolvency
(`total_collateral < total_debt`), WITHOUT the `$5` dust cap. -/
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
    ∀ v, (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold cleanBadDebtFlow at hr
  rw [hAuth, bind_ok] at hr
  obtain ⟨optFlash, hFl, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  have hFlNe : optFlash ≠ some true := fun hEq => hNoFlash (hFl.trans (by simp [hEq]))
  have hIsSoc : positions.liquidation.curve.is_socializable_bad_debt
      totals.total_debt totals.total_collateral = ok false :=
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates
      totals.total_debt totals.total_collateral).1 hSolvent
  simp [hFlNe, hAcc, hTotals, hIsSoc, Result.fail_eq_vis] at hr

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
    ∀ v, (HostBridge.runAtomic (cleanBadDebtFlow caller controllerAddr) env req).1 ≠ ok v := by
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold cleanBadDebtFlow at hr
  rw [hAuth, bind_ok] at hr
  obtain ⟨optFlash, hFl, hr⟩ := ControllerAeneas.Proofs.pl_bind_ok hr
  have hFlNe : optFlash ≠ some true := fun hEq => hNoFlash (hFl.trans (by simp [hEq]))
  have hIsSoc : positions.liquidation.curve.is_socializable_bad_debt
      totals.total_debt totals.total_collateral = ok false :=
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates
      totals.total_debt totals.total_collateral).2.1 hAboveCap
  simp [hFlNe, hAcc, hTotals, hIsSoc, Result.fail_eq_vis] at hr

theorem cleanBadDebtFlow_spec (caller : StellarAsset.Address) (controllerAddr : Auth.ContractId)
    (env next : EnvState) (req : BadDebtRequest) (out : BadDebtOutput)
    (hFlow : cleanBadDebtFlow caller controllerAddr env req = ok (out, next)) :
    out.totals.total_collateral.val < out.totals.total_debt.val ∧
    out.totals.total_collateral.val ≤ 5 * 10^18 ∧
    HostBridge.storageGet next .persistent accountCodec req.accountId = ok none ∧
    HostBridge.storageGet next .persistent nftOwnerCodec req.accountId = ok none := by
  unfold cleanBadDebtFlow at hFlow
  obtain ⟨e1, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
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
        by_cases hAd : admits = true
        · simp only [hAd, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hFlow
          obtain ⟨e2, hClean, hRet⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
          simp only [ok.injEq, Prod.mk.injEq] at hRet
          rcases hRet with ⟨rfl, rfl⟩
          have hGates := (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates
            totals.total_debt totals.total_collateral).2.2.mp (hAd ▸ hSoc)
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
                simp only [ok.injEq, Prod.mk.injEq] at hBurnRet
                obtain ⟨_, rfl⟩ := hBurnRet
                have hCtxCtrl := HostBridge.requireAuth_preserves_ctx hCtrlAuth
                have hCtxRemNft := HostBridge.storageRemove_preserves_ctx hRemNft
                have hGetAccRem : HostBridge.storageGet eRemAcc .persistent accountCodec req.accountId = ok none :=
                  HostBridge.storageGet_after_remove hRemAcc
                have hGetAccCtrl : HostBridge.storageGet eCtrlAuth .persistent accountCodec req.accountId = ok none := by
                  rw [HostBridge.storageGet_congr_slot (by rw [hCtxCtrl])
                    (HostBridge.requireAuth_preserves_non_temp_slots hCtrlAuth _ (by simp [Storage.Context.slot])),
                    hGetAccRem]
                have hGetAccNft : HostBridge.storageGet eRemNft .persistent accountCodec req.accountId = ok none := by
                  rw [HostBridge.storageGet_congr_slot (by rw [hCtxRemNft])
                    (HostBridge.storageRemove_preserves_other_slots hRemNft _ (by
                      intro hEq
                      have hK := congrArg (·.key) hEq
                      simp [SorobanLean.Host.Storage.Context.slot, accountCodec, nftOwnerCodec] at hK
                      exact absurd hK (by decide))),
                    hGetAccCtrl]
                have hGetAccEmit : HostBridge.storageGet e2 .persistent accountCodec req.accountId = ok none := by
                  rw [HostBridge.storageGet_after_emitEvent hEmit, hGetAccNft]
                have hGetNftRem : HostBridge.storageGet eRemNft .persistent nftOwnerCodec req.accountId = ok none :=
                  HostBridge.storageGet_after_remove hRemNft
                have hGetNftEmit : HostBridge.storageGet e2 .persistent nftOwnerCodec req.accountId = ok none := by
                  rw [HostBridge.storageGet_after_emitEvent hEmit, hGetNftRem]
                exact ⟨hGates.1, hGates.2, hGetAccEmit, hGetNftEmit⟩
            · simp [hCtrlEq, Result.fail_eq_vis] at hBurn
        · have hAdF : admits = false := by cases admits <;> simp_all
          simp [hAdF, Result.fail_eq_vis] at hFlow

theorem forceSocializeBadDebtFlow_non_admin_rolls_back (caller admin : StellarAsset.Address)
    (controllerAddr : Auth.ContractId) (env : EnvState) (req : BadDebtRequest)
    (hNonAdmin : caller ≠ admin) :
    HostBridge.runAtomic (forceSocializeBadDebtFlow caller admin controllerAddr) env req =
      (.fail .panic, env) := by
  apply HostBridge.runAtomic_fail_rolls_back
  simp [forceSocializeBadDebtFlow, hNonAdmin]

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
  apply runAtomic_not_ok_rolls_back
  intro r hr
  unfold forceSocializeBadDebtFlow at hr
  subst hAdmin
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
  · subst hAd
    simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hFlow
    obtain ⟨e1, _, hFlow⟩ := ControllerAeneas.Proofs.pl_bind_ok hFlow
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
            simp only [ok.injEq, Prod.mk.injEq] at hRet
            rcases hRet with ⟨rfl, rfl⟩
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
                  simp only [ok.injEq, Prod.mk.injEq] at hBurnRet
                  obtain ⟨_, rfl⟩ := hBurnRet
                  have hCtxCtrl := HostBridge.requireAuth_preserves_ctx hCtrlAuth
                  have hCtxRemNft := HostBridge.storageRemove_preserves_ctx hRemNft
                  have hGetAccRem : HostBridge.storageGet eRemAcc .persistent accountCodec req.accountId = ok none :=
                    HostBridge.storageGet_after_remove hRemAcc
                  have hGetAccCtrl : HostBridge.storageGet eCtrlAuth .persistent accountCodec req.accountId = ok none := by
                    rw [HostBridge.storageGet_congr_slot (by rw [hCtxCtrl])
                      (HostBridge.requireAuth_preserves_non_temp_slots hCtrlAuth _ (by simp [Storage.Context.slot])),
                      hGetAccRem]
                  have hGetAccNft : HostBridge.storageGet eRemNft .persistent accountCodec req.accountId = ok none := by
                    rw [HostBridge.storageGet_congr_slot (by rw [hCtxRemNft])
                      (HostBridge.storageRemove_preserves_other_slots hRemNft _ (by
                        intro hEq
                        have hK := congrArg (·.key) hEq
                        simp [SorobanLean.Host.Storage.Context.slot, accountCodec, nftOwnerCodec] at hK
                        exact absurd hK (by decide))),
                      hGetAccCtrl]
                  have hGetAccEmit : HostBridge.storageGet e2 .persistent accountCodec req.accountId = ok none := by
                    rw [HostBridge.storageGet_after_emitEvent hEmit, hGetAccNft]
                  have hGetNftRem : HostBridge.storageGet eRemNft .persistent nftOwnerCodec req.accountId = ok none :=
                    HostBridge.storageGet_after_remove hRemNft
                  have hGetNftEmit : HostBridge.storageGet e2 .persistent nftOwnerCodec req.accountId = ok none := by
                    rw [HostBridge.storageGet_after_emitEvent hEmit, hGetNftRem]
                  exact ⟨rfl, by simp only; omega, hGetAccEmit, hGetNftEmit⟩
              · simp [hCtrlEq, Result.fail_eq_vis] at hBurn
  · simp [hAd, Result.fail_eq_vis] at hFlow

/-- `get_delegates` (`contracts/controller/src/storage/account.rs:176-181`): returns the stored
delegates ONLY when `grant.granted_by == owner`, else `[]` (auto-invalidating on NFT transfer). -/
def getDelegates (env : EnvState) (accountId : Nat) (owner : Auth.ContractId) :
    Result (List Auth.ContractId) := do
  let optGrant ← HostBridge.storageGet env .persistent delegateCodec accountId
  match optGrant with
  | none => ok []
  | some grant =>
    if grant.grantedBy = owner then ok grant.delegates else ok []

/-- `is_owner_or_delegate` (`contracts/controller/src/account.rs:115-127`). -/
def isOwnerOrDelegate (env : EnvState) (accountId : Nat)
    (caller currentOwner : Auth.ContractId) (isActiveManager : Bool) : Result Bool := do
  if caller = currentOwner then ok true
  else if !isActiveManager then ok false
  else do
    let dels ← getDelegates env accountId currentOwner
    ok (dels.contains caller)

/-- `add_delegate` (`contracts/controller/src/storage/account.rs:203-221` + `account.rs:242-275`). -/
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

/-- `remove_delegate` (`contracts/controller/src/storage/account.rs:226-247`): deletes stale grants
(`grant.granted_by ≠ caller`) from storage so they cannot reactivate if the NFT returns. -/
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
              { grantedBy := caller, delegates := nextDels }

/-- **NFT-transfer delegate auto-invalidation (`storage/account.rs:176-181`):**
When owner `A` adds delegate `D` on `accountId`, and then transfers the PositionNft from `A` to `B`
(`B ≠ A`), BOTH:
1. `getDelegates env2 accountId B = ok []` (stale grant stamped by `A` is ignored for `B`),
2. `isOwnerOrDelegate env2 accountId D B true = ok false` (when `D ≠ B`), and
3. `isOwnerOrDelegate env2 accountId A B true = ok false` (old owner `A` also loses access). -/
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
  obtain ⟨e1, _, hAdd⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
  obtain ⟨optOwner, _, hAdd⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
  cases optOwner with
  | none => simp [Result.fail_eq_vis] at hAdd
  | some own0 =>
    by_cases hOwnEq : own0 = ownerA
    · rw [hOwnEq] at hAdd
      simp only [ne_eq, not_true_eq_false, ↓reduceIte, Bool.not_true, Bool.false_eq_true] at hAdd
      obtain ⟨dels, _, hSetDel⟩ := ControllerAeneas.Proofs.pl_bind_ok hAdd
      let gVal : DelegateGrantVal :=
        { grantedBy := ownerA,
          delegates := if dels.contains delegateD then dels else dels ++ [delegateD] }
      have hDel1 : HostBridge.storageGet env1 .persistent delegateCodec accountId = ok (some gVal) :=
        HostBridge.storageGet_after_set hSetDel (delegateCodec_roundtrip _)
      unfold positionNftTransfer at hXfer
      obtain ⟨eX1, hXAuth, hXfer⟩ := ControllerAeneas.Proofs.pl_bind_ok hXfer
      obtain ⟨optOwn1, _, hXfer⟩ := ControllerAeneas.Proofs.pl_bind_ok hXfer
      cases optOwn1 with
      | none => simp [Result.fail_eq_vis] at hXfer
      | some own1 =>
        by_cases hOwn1Eq : own1 = ownerA
        · rw [hOwn1Eq] at hXfer
          simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hXfer
          have hCtxX1 := HostBridge.requireAuth_preserves_ctx hXAuth
          have hCtxX2 := HostBridge.storageSet_preserves_ctx hXfer
          have hDelX1 : HostBridge.storageGet eX1 .persistent delegateCodec accountId = ok (some gVal) := by
            rw [HostBridge.storageGet_congr_slot (by rw [hCtxX1])
              (HostBridge.requireAuth_preserves_non_temp_slots hXAuth _ (by simp [Storage.Context.slot])),
              hDel1]
          have hDel2 : HostBridge.storageGet env2 .persistent delegateCodec accountId = ok (some gVal) := by
            rw [HostBridge.storageGet_congr_slot (by rw [hCtxX2])
              (HostBridge.storageSet_preserves_other_slots hXfer _ (by
                intro hEq
                have hK := congrArg (·.key) hEq
                simp [SorobanLean.Host.Storage.Context.slot, delegateCodec, nftOwnerCodec] at hK
                exact absurd hK (by decide))),
              hDelX1]
          have hOwn2 : HostBridge.storageGet env2 .persistent nftOwnerCodec accountId = ok (some ownerB) :=
            HostBridge.storageGet_after_set hXfer (nftOwnerCodec_roundtrip _)
          have hGetDels : getDelegates env2 accountId ownerB = ok [] := by
            simp [getDelegates, hDel2, gVal, hNe]
          refine ⟨hOwn2, hGetDels, fun hDNe => ?_, ?_⟩
          · simp [isOwnerOrDelegate, hDNe, hGetDels]
          · simp [isOwnerOrDelegate, hNe, hGetDels]
        · have hNeOwn1 : own1 ≠ ownerA := hOwn1Eq
          dsimp only at hXfer
          simp [hNeOwn1, Result.fail_eq_vis] at hXfer
    · have hNeOwn0 : own0 ≠ ownerA := hOwnEq
      dsimp only at hAdd
      simp [hNeOwn0, Result.fail_eq_vis] at hAdd

theorem inactive_manager_rejected_even_if_delegated (env : EnvState)
    (accountId : Nat) (caller owner : Auth.ContractId) (hNe : caller ≠ owner) :
    isOwnerOrDelegate env accountId caller owner false = ok false := by
  simp [isOwnerOrDelegate, hNe]

/-- Removing stale delegates as new owner `B` clears the storage slot so even if the NFT
returns to `A`, `A`'s old delegates remain invalidated. -/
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
  have hOwnE1 : optOwn = some ownerB := by
    have hSlotEq : HostBridge.storageGet e1 .persistent nftOwnerCodec accountId =
        HostBridge.storageGet env0 .persistent nftOwnerCodec accountId :=
      HostBridge.storageGet_congr_slot (by rw [hCtx1])
        (HostBridge.requireAuth_preserves_non_temp_slots hAuth _ (by simp [Storage.Context.slot]))
    rw [hSlotEq, hOwnB, ok.injEq] at hGetOwn
    exact hGetOwn.symm
  subst hOwnE1
  simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hRem
  obtain ⟨optGrant, hGetGr, hRem⟩ := ControllerAeneas.Proofs.pl_bind_ok hRem
  have hGrE1 : optGrant = some { grantedBy := ownerA, delegates := [delegateD] } := by
    have hSlotEq : HostBridge.storageGet e1 .persistent delegateCodec accountId =
        HostBridge.storageGet env0 .persistent delegateCodec accountId :=
      HostBridge.storageGet_congr_slot (by rw [hCtx1])
        (HostBridge.requireAuth_preserves_non_temp_slots hAuth _ (by simp [Storage.Context.slot]))
    rw [hSlotEq, hDel, ok.injEq] at hGetGr
    exact hGetGr.symm
  subst hGrE1
  simp only [hNe, not_false_eq_true, ↓reduceIte] at hRem
  have hDel1 : HostBridge.storageGet env1 .persistent delegateCodec accountId = ok none :=
    HostBridge.storageGet_after_remove hRem
  unfold positionNftTransfer at hBack
  obtain ⟨eB1, hBAuth, hBack⟩ := ControllerAeneas.Proofs.pl_bind_ok hBack
  obtain ⟨optOwnB, _, hBack⟩ := ControllerAeneas.Proofs.pl_bind_ok hBack
  cases optOwnB with
  | none => simp [Result.fail_eq_vis] at hBack
  | some ownB =>
    by_cases hOwnEq : ownB = ownerB
    · rw [hOwnEq] at hBack
      simp only [ne_eq, not_true_eq_false, ↓reduceIte] at hBack
      have hCtxB1 := HostBridge.requireAuth_preserves_ctx hBAuth
      have hCtxB2 := HostBridge.storageSet_preserves_ctx hBack
      have hDelB1 : HostBridge.storageGet eB1 .persistent delegateCodec accountId = ok none := by
        rw [HostBridge.storageGet_congr_slot (by rw [hCtxB1])
          (HostBridge.requireAuth_preserves_non_temp_slots hBAuth _ (by simp [Storage.Context.slot])),
          hDel1]
      have hDel2 : HostBridge.storageGet env2 .persistent delegateCodec accountId = ok none := by
        rw [HostBridge.storageGet_congr_slot (by rw [hCtxB2])
          (HostBridge.storageSet_preserves_other_slots hBack _ (by
            intro hEq
            have hK := congrArg (·.key) hEq
            simp [SorobanLean.Host.Storage.Context.slot, delegateCodec, nftOwnerCodec] at hK
            exact absurd hK (by decide))),
          hDelB1]
      simp [getDelegates, hDel2] at hGet
      exact ⟨hDel1, hGet⟩
    · have hNeOwnB : ownB ≠ ownerB := hOwnEq
      simp [hNeOwnB, Result.fail_eq_vis] at hBack

end BadDebtNftDelegates

/-! ## 8. Extended Concrete Non-Vacuity Witnesses -/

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
    invocation :=
      { root := ⟨⟨wSacId, "transfer", []⟩, []⟩,
        consumed := [],
        frames := [⟨⟨wSacId, "transfer", []⟩, none⟩] } }

private def wInitAuth : SourceAccountAuth.State :=
  { source := 0#256,
    frames := [⟨wSacId, "transfer", []⟩, ⟨wLId, "liquidate", []⟩],
    trackers := [],
    invokerTrackers := [wPoolTracker] }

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
  { ctx := wCtx,
    state := { store := wBaseStore, auth := wInitAuth, contractTtl := wInitTtl, events := #[] } }

private theorem wCtx_permissive : ConcreteWitness.PermissiveCtx wCtx wSacId 1000000 :=
  { contractEq := rfl, storagePermits := fun _ => rfl,
    ttlPermits := fun _ => rfl, ttlFresh := by decide }

private theorem wBase_wf :
    ConcreteWitness.WellFormedSacToken wSacId [wLId, wPId] 1000000 wBaseEnv.state
      (fun id => if id = wLId then 2000 else 500) := by
  have hNeLP : wLId ≠ wPId := by decide
  have hMetaNeAsset : SacMetadata.metadataKey ≠ SacMetadata.assetKey := by
    simp [SacMetadata.metadataKey, SacMetadata.assetKey, SacMetadata.symbolValue]
  have hBalNe : SacContractBalance.key wPId ≠ SacContractBalance.key wLId := by
    intro h
    have := SacConservation.sacSlot_ne_of_ne hNeLP.symm wStorageCtx
    exact this (by simp [Storage.Context.slot, h])
  refine
    { noSigned := rfl,
      ttlLive := by simp [wBaseEnv, wInitTtl, wTtlCtx, ContractTtl.slot],
      noRef := fun cid ref => by
        simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot, SacMetadata.assetKey,
          SacMetadata.metadataKey, SacContractBalance.key, nftControllerCodec],
      noRefTtl := fun ref => by simp [wBaseEnv, wInitTtl, wTtlCtx, ContractTtl.slot],
      hasAsset := by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot],
      hasMeta := by
        simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot, hMetaNeAsset],
      hasBal := fun owner hMem => by
        rcases List.mem_cons.mp hMem with rfl | hMem2
        · refine ⟨by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot],
            by simp [SacContractBalance.Fits]⟩
        · have hOw : owner = wPId := by simpa using hMem2
          subst hOw
          refine ⟨by simp [wBaseEnv, wBaseStore, wStorageCtx, Storage.Context.slot, hBalNe, hNeLP.symm], by
            rw [ite_eq_right hNeLP.symm]; simp [SacContractBalance.Fits]⟩ }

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

/-- **Non-vacuity 1 (Negative / Zero / `i128::MIN` / Empty / Overflow rejection):**
Concrete atomic rollback of `liquidatePlanFlow` and `liquidateExecutionFlow` on negative (`-1`),
zero (`0`), `i128::MIN`, empty (`[]`), and overflowing (`i128::MAX + 1`) payments. -/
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
  have h1 := liquidatePlanFlow_empty_or_nonpos_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
  have h2 := liquidateExecutionFlow_empty_or_nonpos_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
  simp only [List.mem_cons, List.not_mem_nil, or_false] at hMem
  rcases hMem with rfl | rfl | rfl | rfl | rfl
  · exact ⟨(h1 (mkPlanReq []) (Or.inl rfl)).1, (h1 (mkPlanReq []) (Or.inl rfl)).2,
      (h2 (mkExecReq []) (Or.inl rfl)).1, (h2 (mkExecReq []) (Or.inl rfl)).2⟩
  · have hBad : ∃ p ∈ ((mkPlanReq [(kKey, (-1)#i128)]).payments : List _), p.2.val ≤ 0 :=
      ⟨(kKey, (-1)#i128), List.mem_cons_self, by decide⟩
    exact ⟨(h1 (mkPlanReq _) (Or.inr hBad)).1, (h1 (mkPlanReq _) (Or.inr hBad)).2,
      (h2 (mkExecReq _) (Or.inr hBad)).1, (h2 (mkExecReq _) (Or.inr hBad)).2⟩
  · have hBad : ∃ p ∈ ((mkPlanReq [(kKey, 0#i128)]).payments : List _), p.2.val ≤ 0 :=
      ⟨(kKey, 0#i128), List.mem_cons_self, by decide⟩
    exact ⟨(h1 (mkPlanReq _) (Or.inr hBad)).1, (h1 (mkPlanReq _) (Or.inr hBad)).2,
      (h2 (mkExecReq _) (Or.inr hBad)).1, (h2 (mkExecReq _) (Or.inr hBad)).2⟩
  · have hBad : ∃ p ∈ ((mkPlanReq [(kKey, minI128)]).payments : List _), p.2.val ≤ 0 :=
      ⟨(kKey, minI128), List.mem_cons_self, by decide⟩
    exact ⟨(h1 (mkPlanReq _) (Or.inr hBad)).1, (h1 (mkPlanReq _) (Or.inr hBad)).2,
      (h2 (mkExecReq _) (Or.inr hBad)).1, (h2 (mkExecReq _) (Or.inr hBad)).2⟩
  · have hOvf : ∃ k, ControllerAeneas.Proofs.keyPaymentSum
        [(kKey, maxI128), (kKey, 1#i128)] k ≥ 2^127 := by
      refine ⟨kKey, ?_⟩
      have hm : maxI128.val = 170141183460469231731687303715884105727 := rfl
      have h1v : (1#i128 : Std.I128).val = 1 := rfl
      rw [ControllerAeneas.Proofs.keyPaymentSum_cons, ControllerAeneas.Proofs.keyPaymentSum_cons]
      simp [ControllerAeneas.Proofs.keyPaymentSum, hm, h1v]
    exact ⟨(liquidatePlanFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
        (mkPlanReq _) hOvf).1,
      (liquidatePlanFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
        (mkPlanReq _) hOvf).2,
      (liquidateExecutionFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
        (mkExecReq _) hOvf).1,
      (liquidateExecutionFlow_overflow_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
        (mkExecReq _) hOvf).2⟩

/-- **Non-vacuity 2 (`SeizeMode::Credit`):**
Concrete split conservation (`deb = 1000 = 990 + 10 = cred + fee`), receiver risk-stamp
preservation (`8500#u32`), `-fee` spoke-usage delta (`10000 - 10 = 9990`), and concrete atomic
rollbacks on self-credit (`receiverId = accountId`) and spoke mismatch (`spoke 2 ≠ spoke 1`). -/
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
  have hSelf := liquidateCreditFlow_self_credit_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
    { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
      ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
      receivedUsd := 100#i128, receiverId := 7, receiver := recAcc,
      receiverAuthorized := true, listingCfgOf := fun _ => cfg } rfl
  have hMis := liquidateCreditFlow_spoke_mismatch_rolls_back (.contract wLId) (.contract wPId) wBaseEnv
    { accountId := 7, account := ControllerAeneas.Proofs.exAcc, payments := [],
      ctx := ControllerAeneas.Proofs.exCtx, repayAsset := ControllerAeneas.Proofs.exKey.asset,
      receivedUsd := 100#i128, receiverId := 8,
      receiver := { recAcc with spoke_id := 2#u32 },
      receiverAuthorized := true, listingCfgOf := fun _ => cfg } (by decide)
  obtain ⟨e1, hSet, hCtx1, _, _⟩ := storageSet_exists wBaseEnv .persistent spokeUsageCodec
    (1, ControllerAeneas.Proofs.exKey) uInit (fun _ => rfl)
  have hGet1 : HostBridge.storageGet e1 .persistent spokeUsageCodec (1, ControllerAeneas.Proofs.exKey) =
      ok (some uInit) := HostBridge.storageGet_after_set hSet (spokeUsageCodec_roundtrip _)
  obtain ⟨⟨feeR, liqR⟩, hSplitRaw0, hCeil, hSum, _, _, _, _⟩ :=
    ControllerAeneas.Proofs.spec_imp_eq_ok
      (ControllerAeneas.Proofs.split_seized_shares_spec () 1000#i128 100#i128 1000#u32
        (by decide) (by decide) (by decide))
  have hCeil10 : FixedPoint.Spec.IsCeil (100 * 1000) (10^4) 10 := by
    unfold FixedPoint.Spec.IsCeil; rw [ite_eq_left (by norm_num)]; norm_num
  have hFeeVal : feeR.val = 10 :=
    FixedPoint.Spec.IsCeil.unique (by norm_num) (by simpa using hCeil) hCeil10
  have hLiqVal : liqR.val = 990 := by
    have hS1 : feeR.val + liqR.val = 1000 := by simpa using hSum
    omega
  have hFeeEq : feeR = 10#i128 := IScalar.eq_of_val_eq hFeeVal
  have hLiqEq : liqR = 990#i128 := IScalar.eq_of_val_eq hLiqVal
  rw [hFeeEq, hLiqEq] at hSplitRaw0
  have hTrySup := ResultLemmas.tryMkOpt_i128_eq (v := 1490) (c := 1490#i128) (by norm_num)
  have hTryUsage := ResultLemmas.tryMkOpt_i128_eq (v := 9990) (c := 9990#i128) (by norm_num)
  have hBeq : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true := by decide
  have hAmtV : (1000#i128 : Std.I128).val = 1000 := rfl
  have hCreditSup : creditReceiverSupplyEntry recAcc.supply_positions
      ControllerAeneas.Proofs.exKey 990 cfg =
      ok [(ControllerAeneas.Proofs.exKey, { recPos with scaled_amount := 1490#i128 })] := by
    simp [creditReceiverSupplyEntry, recAcc, recPos, List.find?, creditExistingSup, hBeq, hTrySup]
  obtain ⟨e2, hSet2, _, _, _⟩ := storageSet_exists e1 .persistent spokeUsageCodec
    (1, ControllerAeneas.Proofs.exKey)
    { suppliedScaled := 9990#i128, borrowedScaled := 500#i128 }
    (fun slot => by rw [hCtx1]; rfl)
  have hGet2 : HostBridge.storageGet e2 .persistent spokeUsageCodec (1, ControllerAeneas.Proofs.exKey) =
      ok (some { suppliedScaled := 9990#i128, borrowedScaled := 500#i128 }) :=
    HostBridge.storageGet_after_set hSet2 (spokeUsageCodec_roundtrip _)
  have hLoop : applyCreditSeizuresLoop 1#u32 (fun _ => cfg) [entry] recAcc e1 =
      ok ({ recAcc with supply_positions :=
            [(ControllerAeneas.Proofs.exKey, { recPos with scaled_amount := 1490#i128 })] },
          [(ControllerAeneas.Proofs.exKey, 1000, 990, 10)], e2) := by
    simp [applyCreditSeizuresLoop, creditSplitForEntry, entry, hSplitRaw0,
      hAmtV, hCreditSup, hGet1, hTryUsage, uInit, hSet2]
  exact ⟨⟨[(ControllerAeneas.Proofs.exKey, 1000, 990, 10)], _, e1, e2,
    hSet, hLoop, rfl, rfl, hGet2⟩, hSelf, hMis⟩

private theorem wAgg_add_exact (prev : Option Std.I128) (amt : Std.I128)
    (hPos : 0 < amt.val) (hFit : ControllerAeneas.Proofs.FitsI128 ((prev.map (·.val)).getD 0 + amt.val)) :
    ∃ next, payment_legs.aggregate_payment_amount () prev amt = ok next ∧
      next.val = (prev.map (·.val)).getD 0 + amt.val := by
  by_contra hNo
  have hFail : ∀ r, payment_legs.aggregate_payment_amount () prev amt ≠ ok r :=
    fun r hr => hNo ⟨r, hr, (ControllerAeneas.Proofs.aggregate_payment_amount_ok_spec () prev amt r hr).2.1⟩
  unfold payment_legs.aggregate_payment_amount validation.require_positive_amount at hFail
  have hBPos : ¬ (amt < 0#i128 ∨ amt = 0#i128) := by
    simp [IScalar.lt_equiv]; omega
  cases prev with
  | none =>
    have hs := core.num.checked_add_IScalar_bv_spec 0#i128 amt
    change ∀ r, (do
        massert (amt > 0#i128)
        let i ← lift (core.option.Option.unwrap_or none 0#i128)
        let o ← lift (core.num.checked_add_IScalar i amt)
        core.option.Option.unwrap_or_else
          payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128 o ()) ≠ ok r at hFail
    cases hc : core.num.checked_add_IScalar 0#i128 amt with
    | none =>
      have h0 : (0#i128 : Std.I128).val = 0 := rfl
      simp only [hc, IScalar.min, IScalar.max, IScalarTy.numBits, h0] at hs
      simp only [ControllerAeneas.Proofs.FitsI128, Option.map_none, Option.getD_none, zero_add] at hFit
      omega
    | some z =>
      exact hFail z (by simp [massert, hPos, lift, core.option.Option.unwrap_or, hc,
        core.option.Option.unwrap_or_else])
  | some p =>
    have hs := core.num.checked_add_IScalar_bv_spec p amt
    change ∀ r, (do
        massert (amt > 0#i128)
        let i ← lift (core.option.Option.unwrap_or (some p) 0#i128)
        let o ← lift (core.num.checked_add_IScalar i amt)
        core.option.Option.unwrap_or_else
          payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128 o ()) ≠ ok r at hFail
    cases hc : core.num.checked_add_IScalar p amt with
    | none =>
      simp only [hc, IScalar.min, IScalar.max, IScalarTy.numBits] at hs
      simp only [ControllerAeneas.Proofs.FitsI128, Option.map_some, Option.getD_some] at hFit
      omega
    | some z =>
      exact hFail z (by simp [massert, hPos, lift, core.option.Option.unwrap_or, hc,
        core.option.Option.unwrap_or_else])

private theorem wAgg_two_same :
    payment_legs.aggregate_positive_payments ()
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] =
      ok [(ControllerAeneas.Proofs.exKey, 1500#i128)] := by
  obtain ⟨v1, hv1, hv1Val⟩ := wAgg_add_exact none 1000#i128 (by decide) (by norm_num [ControllerAeneas.Proofs.FitsI128])
  have hv1Eq : v1 = 1000#i128 := IScalar.eq_of_val_eq (by simpa using hv1Val)
  rw [hv1Eq] at hv1
  obtain ⟨v2, hv2, hv2Val⟩ := wAgg_add_exact (some 1000#i128) 500#i128 (by decide)
    (by norm_num [ControllerAeneas.Proofs.FitsI128])
  have hv2Eq : v2 = 1500#i128 := IScalar.eq_of_val_eq (by simpa using hv2Val)
  rw [hv2Eq] at hv2
  have hEta : (types.HubAssetKey.mk ControllerAeneas.Proofs.exKey.hub_id
      ControllerAeneas.Proofs.exKey.asset) = ControllerAeneas.Proofs.exKey := rfl
  have hB1 : payment_legs.aggregate_positive_payments_loop0.body ()
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] [] [] =
      ok (ControlFlow.cont ([(ControllerAeneas.Proofs.exKey, 500#i128)],
        [ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1000#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift,
      aeneas_soroban_shim.Map.get, hv1, aeneas_soroban_shim.Vec.push_back,
      aeneas_soroban_shim.Map.set, hEta]
  have hB2 : payment_legs.aggregate_positive_payments_loop0.body ()
      [(ControllerAeneas.Proofs.exKey, 500#i128)]
      [ControllerAeneas.Proofs.exKey] [(ControllerAeneas.Proofs.exKey, 1000#i128)] =
      ok (ControlFlow.cont ([], [ControllerAeneas.Proofs.exKey],
        [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift,
      aeneas_soroban_shim.Map.get, hEta, hv2, aeneas_soroban_shim.Map.set]
  have hB3 : payment_legs.aggregate_positive_payments_loop0.body ()
      [] [ControllerAeneas.Proofs.exKey] [(ControllerAeneas.Proofs.exKey, 1500#i128)] =
      ok (ControlFlow.done ([ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  have hStep0 : payment_legs.aggregate_positive_payments_loop0
      [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)] () [] [] =
      ok ([ControllerAeneas.Proofs.exKey], [(ControllerAeneas.Proofs.exKey, 1500#i128)]) := by
    unfold payment_legs.aggregate_positive_payments_loop0
    have hc1 : ∀ a b c s₂,
        payment_legs.aggregate_positive_payments_loop0.body () a b c =
          ok (ControlFlow.cont s₂) →
        loop (fun (iter1, order1, totals1) =>
          payment_legs.aggregate_positive_payments_loop0.body () iter1 order1 totals1) (a, b, c) =
        loop (fun (iter1, order1, totals1) =>
          payment_legs.aggregate_positive_payments_loop0.body () iter1 order1 totals1) s₂ := by
      intro a b c s₂ hs
      rw [loop]
      dsimp only
      simp only [hs, bind_ok]
    have hd1 : ∀ a b c r,
        payment_legs.aggregate_positive_payments_loop0.body () a b c =
          ok (ControlFlow.done r) →
        loop (fun (iter1, order1, totals1) =>
          payment_legs.aggregate_positive_payments_loop0.body () iter1 order1 totals1) (a, b, c) = ok r := by
      intro a b c r hs
      rw [loop]
      dsimp only
      simp only [hs, bind_ok]
    exact Eq.trans (hc1 _ _ _ _ hB1) (Eq.trans (hc1 _ _ _ _ hB2) (hd1 _ _ _ _ hB3))
  have hBL1a : payment_legs.aggregate_positive_payments_loop1.body ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [ControllerAeneas.Proofs.exKey] [] =
      ok (ControlFlow.cont ([], [(ControllerAeneas.Proofs.exKey, 1500#i128)])) := by
    simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      types.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneU32.clone, lift, aeneas_soroban_shim.Map.get, hEta,
      validation.expect_invariant, core.option.Option.unwrap_or_else,
      aeneas_soroban_shim.Vec.push_back]
  have hBL1b : payment_legs.aggregate_positive_payments_loop1.body ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [] [(ControllerAeneas.Proofs.exKey, 1500#i128)] =
      ok (ControlFlow.done [(ControllerAeneas.Proofs.exKey, 1500#i128)]) := by
    simp [payment_legs.aggregate_positive_payments_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  have hLoop1 : payment_legs.aggregate_positive_payments_loop1 [ControllerAeneas.Proofs.exKey] ()
      [(ControllerAeneas.Proofs.exKey, 1500#i128)] [] =
      ok [(ControllerAeneas.Proofs.exKey, 1500#i128)] := by
    unfold payment_legs.aggregate_positive_payments_loop1
    have hc2 : ∀ totals a b s₂,
        payment_legs.aggregate_positive_payments_loop1.body () totals a b =
          ok (ControlFlow.cont s₂) →
        loop (fun (iter1, result1) =>
          payment_legs.aggregate_positive_payments_loop1.body () totals iter1 result1) (a, b) =
        loop (fun (iter1, result1) =>
          payment_legs.aggregate_positive_payments_loop1.body () totals iter1 result1) s₂ := by
      intro totals a b s₂ hs
      rw [loop]
      dsimp only
      simp only [hs, bind_ok]
    have hd2 : ∀ totals a b r,
        payment_legs.aggregate_positive_payments_loop1.body () totals a b =
          ok (ControlFlow.done r) →
        loop (fun (iter1, result1) =>
          payment_legs.aggregate_positive_payments_loop1.body () totals iter1 result1) (a, b) = ok r := by
      intro totals a b r hs
      rw [loop]
      dsimp only
      simp only [hs, bind_ok]
    exact Eq.trans (hc2 _ _ _ _ hBL1a) (hd2 _ _ _ _ hBL1b)
  unfold payment_legs.aggregate_positive_payments
  simp [validation.require_non_empty_payments, aeneas_soroban_shim.Vec.is_empty,
    massert, aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter]
  rw [hStep0, bind_ok]
  exact hLoop1

/-- **Non-vacuity 3 (Full-close `offered = Some(...)` overpayment refund):**
Full end-to-end execution of `liquidateFullCloseWithOfferFlow` on a `WellFormedSacToken` state:
liquidator offers `1500` (`[1000, 500]`) against `actualDebt = 1000`, receives exact `500`
refund (`sacBalOf next wLId = 1000`, `sacBalOf next wPId = 1500`), and wipes `debtScaledAfter = 0`. -/
theorem full_close_overpayment_host_nonvacuous :
    let req : FullCloseOfferRequest :=
      { accountId := 7,
        account := ControllerAeneas.Proofs.exAcc,
        offers := [(ControllerAeneas.Proofs.exKey, 1000#i128), (ControllerAeneas.Proofs.exKey, 500#i128)],
        debtKey := ControllerAeneas.Proofs.exKey,
        debtScaledBefore := (1000 * 10^9)#i128,
        borrowIndex := (10^27)#i128,
        assetDecimals := 18#u32,
        receivedAmount := 1500 }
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
  have hAgg : payment_legs.aggregate_positive_payments () req.offers =
      ok [(ControllerAeneas.Proofs.exKey, 1500#i128)] := wAgg_two_same
  have hStAuthL : StellarAsset.authorize wBaseEnv.state (.contract wLId) (some wBaseEnv.ctx) =
      .ok wBaseEnv.state :=
    ConcreteWitness.authorize_direct_invoker wBaseEnv.state wLId wBaseEnv.ctx rfl rfl (by decide) rfl
  obtain ⟨e2, hTr2, hCtx2, hWf2, hAuth2, _, _, _, _⟩ :=
    ConcreteWitness.sacTransfer_wellFormed_ok (src := wLId) (dst := wPId) (amt := 1500)
      (auth' := wBaseEnv.state.auth) wCtx_permissive wBase_wf
      (by simp) (by simp) hNeLP (by norm_num) (by simp)
      (by simp [SacContractBalance.Fits])
      (by simp [SacContractBalance.Fits, hNeLP.symm]) hStAuthL
  let nextInv : Auth.Tracker RuntimeVal :=
    { root := wPoolTracker.invocation.root,
      consumed := [[]],
      frames := [⟨⟨wSacId, "transfer", []⟩, some []⟩] }
  let nextTrk : InvokerAuth.Tracker := { grantor := wPoolTracker.grantor, invocation := nextInv }
  have hStAuthP : StellarAsset.authorize e2.state (.contract wPId) (some e2.ctx) =
      .ok { e2.state with auth := { e2.state.auth with invokerTrackers := ([] : InvokerAuth.TrackerSet) ++ [nextTrk] } } := by
    have hTrk : e2.state.auth.invokerTrackers = [] ++ [wPoolTracker] := by
      simp [hAuth2, wBaseEnv, wInitAuth]
    have hAuthP := ConcreteWitness.authorize_grant_suffix e2.state wPId e2.ctx
      (cur := ⟨wSacId, "transfer", []⟩) (inv := ⟨wLId, "liquidate", []⟩) (rest := [])
      hWf2.noSigned (by simp [hAuth2, wBaseEnv, wInitAuth]) (by decide) rfl (by decide) hTrk
      (fun _ ht => by simp at ht) rfl rfl rfl rfl rfl
    simpa [nextTrk, nextInv] using hAuthP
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
    have hRead := ConcreteWitness.sacBalanceRead_wellFormed (ctx := e3.ctx)
      (by rw [hCtx3, hCtx2]; exact wCtx_permissive) hWf3 (owner := wLId) (by simp)
    have hEq := SacConservation.sacBalOf_eq_of_read hRead
    change SacConservation.sacBalOf e3.ctx.contractId e3.state.store wLId = _ at hEq
    rw [hEq]
    simp [SacConservation.sacBalanceVal, ConcreteWitness.updateBal, hNeLP]
  have hBalP : SacConservation.sacBalOf e3.ctx.contractId e3.state.store wPId = 1500 := by
    have hRead := ConcreteWitness.sacBalanceRead_wellFormed (ctx := e3.ctx)
      (by rw [hCtx3, hCtx2]; exact wCtx_permissive) hWf3 (owner := wPId) (by simp)
    have hEq := SacConservation.sacBalOf_eq_of_read hRead
    change SacConservation.sacBalOf e3.ctx.contractId e3.state.store wPId = _ at hEq
    rw [hEq]
    simp [SacConservation.sacBalanceVal, ConcreteWitness.updateBal, hNeLP.symm]
  have hFind : [(ControllerAeneas.Proofs.exKey, 1500#i128)].find?
      (fun p => hubAssetKeyBEq p.1 req.debtKey) = some (ControllerAeneas.Proofs.exKey, 1500#i128) := by
    have hSelf : hubAssetKeyBEq ControllerAeneas.Proofs.exKey ControllerAeneas.Proofs.exKey = true := by decide
    simp [req, hSelf]
  have h1500 : (1500#i128 : Std.I128).val = 1500 := rfl
  have hFlowOk : liquidateFullCloseWithOfferFlow (.contract wLId) (.contract wPId) wBaseEnv req =
      ok ({ offeredAmount := 1500, actualDebt := 1000, netRepay := 1000, excessRefund := 500,
            debtBurned := (1000 * 10^9)#i128.val, debtScaledAfter := 0 }, e3) := by
    simp [liquidateFullCloseWithOfferFlow, hAgg, hAuthOk, hFind, hTr2, hActDebtVal,
      computeDebtBurn, req, hTr3, h1500]
  exact ⟨_, e3, hFlowOk, rfl, rfl, rfl, hBalL, hBalP⟩

/-- **Non-vacuity 4 (Bad-debt insolvency & `$5` dust-cap gates):**
Concrete gates: permissionless `cleanBadDebt` accepts `4 WAD < 10 WAD` (`4 WAD ≤ 5 WAD`) and rolls back
at `6 WAD` (above `$5` cap) and `12 WAD` (solvent); admin-only `forceSocializeBadDebt` rejects non-admin
and solvent states, while `executeBadDebtCleanupHost` deletes both account and PositionNft records. -/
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
  have h4 : positions.liquidation.curve.is_socializable_bad_debt d10 c4 = ok true :=
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c4).2.2.mpr
      ⟨by decide, by decide⟩
  have h6 : positions.liquidation.curve.is_socializable_bad_debt d10 c6 = ok false :=
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c6).2.1 (by decide)
  have h12 : positions.liquidation.curve.is_socializable_bad_debt d10 c12 = ok false :=
    (ControllerAeneas.Proofs.is_socializable_bad_debt_strict_gates d10 c12).1 (by decide)
  have hNonAdmin := forceSocializeBadDebtFlow_non_admin_rolls_back
    (.contract wOwnerA) (.contract wCtrlId) wCtrlId wBaseEnv
    { accountId := 7, ctx := ControllerAeneas.Proofs.exCtx } (by decide)
  let cleanEnv : EnvState :=
    { wBaseEnv with state := { wBaseEnv.state with auth :=
      { source := 0#256, frames := [⟨wSacId, "clean", []⟩, ⟨wCtrlId, "clean", []⟩],
        trackers := [], invokerTrackers := [] } } }
  obtain ⟨env0, hSetOwn, hCtx0, hAuth0, hSign0⟩ :=
    storageSet_exists cleanEnv .persistent nftOwnerCodec 7 wOwnerA (fun _ => rfl)
  obtain ⟨eRemAcc, hRemAcc, hCtxRA, hAuthRA, hSignRA⟩ :=
    storageRemove_exists env0 .persistent accountCodec 7 (by rw [hCtx0]; rfl)
  have hCtrlAtRemAcc : HostBridge.storageGet eRemAcc .persistent nftControllerCodec () = ok (some wCtrlId) := by
    have hSlot1 : wStorageCtx.slot .persistent (nftControllerCodec.encodeKey ()) ≠
        wStorageCtx.slot .persistent (accountCodec.encodeKey 7) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, nftControllerCodec, accountCodec] at hK
    have hSlot2 : wStorageCtx.slot .persistent (nftControllerCodec.encodeKey ()) ≠
        wStorageCtx.slot .persistent (nftOwnerCodec.encodeKey 7) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, nftControllerCodec, nftOwnerCodec] at hK
    have hCtrl0 : HostBridge.storageGet cleanEnv .persistent nftControllerCodec () = ok (some wCtrlId) := by
      have hk3 : nftControllerCodec.encodeKey () ≠ SacContractBalance.key wLId := by
        simp [nftControllerCodec, SacContractBalance.key]
      have hk4 : nftControllerCodec.encodeKey () ≠ SacContractBalance.key wPId := by
        simp [nftControllerCodec, SacContractBalance.key]
      simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
        Storage.getContractData, Storage.enforce, Storage.Access.permits, Storage.Context.slot,
        Storage.valueAt, cleanEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx,
        Except.mapError, Except.map, nftControllerCodec_roundtrip, hk3, hk4]
    rw [HostBridge.storageGet_congr_slot (by rw [hCtxRA, hCtx0])
      (HostBridge.storageRemove_preserves_other_slots hRemAcc _ (by rw [hCtx0]; exact hSlot1)),
      HostBridge.storageGet_congr_slot (by rw [hCtx0])
      (HostBridge.storageSet_preserves_other_slots hSetOwn _ hSlot2),
      hCtrl0]
  have hCtrlAuth : HostBridge.requireAuth eRemAcc (.contract wCtrlId) = ok eRemAcc := by
    have hAuthE : eRemAcc.state.auth = cleanEnv.state.auth := by rw [hAuthRA, hAuth0]
    have hSignE : eRemAcc.state.signedAuthorization = none := by rw [hSignRA, hSign0]; rfl
    exact ConcreteWitness.requireAuth_direct_invoker eRemAcc wCtrlId hSignE
      (by rw [hAuthE]) (by decide) rfl
  have hOwnAtRemAcc : HostBridge.storageGet eRemAcc .persistent nftOwnerCodec 7 = ok (some wOwnerA) := by
    have hSlotNe : wStorageCtx.slot .persistent (nftOwnerCodec.encodeKey 7) ≠
        wStorageCtx.slot .persistent (accountCodec.encodeKey 7) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, nftOwnerCodec, accountCodec] at hK
      exact absurd hK (by decide)
    rw [HostBridge.storageGet_congr_slot (by rw [hCtxRA])
      (HostBridge.storageRemove_preserves_other_slots hRemAcc _ (by rw [hCtx0]; exact hSlotNe)),
      HostBridge.storageGet_after_set hSetOwn (nftOwnerCodec_roundtrip _)]
  obtain ⟨eRemNft, hRemNft, hCtxRN, _, _⟩ :=
    storageRemove_exists eRemAcc .persistent nftOwnerCodec 7 (by rw [hCtxRA, hCtx0]; rfl)
  let evTopics : List RuntimeVal := [.symbol "clean_bad_debt".toUTF8]
  let evData : RuntimeVal := .vector [.u64 (BitVec.ofNat 64 7),
    .int128 .signed totals4.total_debt.bv, .int128 .signed totals4.total_collateral.bv]
  let eClean : EnvState :=
    { eRemNft with state := { eRemNft.state with
        events := Events.publish eRemNft.state.events eRemNft.ctx.contractId evTopics evData } }
  have hEmit : HostBridge.emitEvent eRemNft evTopics evData = ok eClean := rfl
  have hBurnOk : positionNftBurn (.contract wCtrlId) eRemAcc 7 = ok (wOwnerA, eRemNft) := by
    simp [positionNftBurn, hCtrlAtRemAcc, hCtrlAuth, hOwnAtRemAcc, hRemNft]
  have hCleanOk : executeBadDebtCleanupHost wCtrlId env0 7 acc7 totals4 = ok eClean := by
    simp only [executeBadDebtCleanupHost, hRemAcc, hBurnOk, bind_ok]
    exact hEmit
  have hGetAccClean : HostBridge.storageGet eClean .persistent accountCodec 7 = ok none := by
    have hSlotNe : eRemAcc.ctx.storage.slot .persistent (accountCodec.encodeKey 7) ≠
        eRemAcc.ctx.storage.slot .persistent (nftOwnerCodec.encodeKey 7) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, accountCodec, nftOwnerCodec] at hK
      exact absurd hK (by decide)
    rw [HostBridge.storageGet_after_emitEvent hEmit,
      HostBridge.storageGet_congr_slot (by rw [hCtxRN])
        (HostBridge.storageRemove_preserves_other_slots hRemNft _ hSlotNe),
      HostBridge.storageGet_after_remove hRemAcc]
  have hGetNftClean : HostBridge.storageGet eClean .persistent nftOwnerCodec 7 = ok none := by
    rw [HostBridge.storageGet_after_emitEvent hEmit, HostBridge.storageGet_after_remove hRemNft]
  exact ⟨h4, h6, h12, ⟨cleanEnv, env0, eClean, rfl, hSetOwn, hCleanOk, hGetAccClean, hGetNftClean⟩, hNonAdmin⟩

/-- **Non-vacuity 5 (`PositionNft` controller-only ops & NFT-transfer delegate invalidation):**
Concrete execution proving controller-only mint succeeds, non-controller mint/burn/upgrade and
indebted account burn roll back, and NFT transfer invalidates prior owner's delegate. -/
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
  have hCtrlBase : HostBridge.storageGet emptyCtrlEnv .persistent nftControllerCodec () =
      ok (some wCtrlId) := by
    have hk3 : nftControllerCodec.encodeKey () ≠ SacContractBalance.key wLId := by
      simp [nftControllerCodec, SacContractBalance.key]
    have hk4 : nftControllerCodec.encodeKey () ≠ SacContractBalance.key wPId := by
      simp [nftControllerCodec, SacContractBalance.key]
    simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
      Storage.getContractData, Storage.enforce, Storage.Access.permits, Storage.Context.slot,
      Storage.valueAt, emptyCtrlEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx,
      Except.mapError, Except.map, nftControllerCodec_roundtrip, hk3, hk4]
  have hMintNR := positionNftMint_non_controller_rolls_back (.contract wOwnerA)
    emptyCtrlEnv wOwnerA wCtrlId hCtrlBase (by decide)
  have hBurnNR := positionNftBurn_non_controller_rolls_back (.contract wOwnerA)
    emptyCtrlEnv 1 wCtrlId hCtrlBase (by decide)
  have hUpgNR := positionNftUpgrade_non_controller_rolls_back (.contract wOwnerA)
    emptyCtrlEnv 42 wCtrlId hCtrlBase (by decide)
  obtain ⟨eDebt, hSetDebt, _, _, _⟩ :=
    storageSet_exists emptyCtrlEnv .persistent accountCodec 1 debtAcc (fun _ => rfl)
  have hFitDebt : AccountHandlesFit debtAcc := by
    refine ⟨by simp [debtAcc], fun _ hp => by simp [debtAcc] at hp, fun p hp => ?_⟩
    simp [debtAcc, ControllerAeneas.Proofs.exKey] at hp; rcases hp with rfl; norm_num
  have hDebtBurn := controllerCleanupBurn_indebted_rolls_back wCtrlId eDebt 1 debtAcc
    (HostBridge.storageGet_after_set hSetDebt (accountCodec_roundtrip_of_handlesFit hFitDebt))
    (by simp [debtAcc])
  let mEnv : EnvState :=
    { emptyCtrlEnv with state := { emptyCtrlEnv.state with auth :=
      { source := 0#256, frames := [⟨wSacId, "m", []⟩, ⟨wCtrlId, "m", []⟩],
        trackers := [], invokerTrackers := [] } } }
  have hCtrlM : HostBridge.storageGet mEnv .persistent nftControllerCodec () = ok (some wCtrlId) :=
    hCtrlBase
  have hAuthM : HostBridge.requireAuth mEnv (.contract wCtrlId) = ok mEnv :=
    ConcreteWitness.requireAuth_direct_invoker mEnv wCtrlId rfl rfl (by decide) rfl
  have hNextM : HostBridge.storageGet mEnv .persistent nftNextIdCodec () = ok none := by
    have hk3 : nftNextIdCodec.encodeKey () ≠ SacContractBalance.key wLId := by
      simp [nftNextIdCodec, SacContractBalance.key]
    have hk4 : nftNextIdCodec.encodeKey () ≠ SacContractBalance.key wPId := by
      simp [nftNextIdCodec, SacContractBalance.key]
    have hk5 : nftNextIdCodec.encodeKey () ≠ nftControllerCodec.encodeKey () := by
      simp [nftNextIdCodec, nftControllerCodec]; decide
    simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
      Storage.enforce, Storage.Access.permits, Storage.Context.slot, Storage.valueAt,
      mEnv, emptyCtrlEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx, hk3, hk4, hk5]
  obtain ⟨m1, hSetOwn1, hCtxM1, _, hSignM1⟩ :=
    storageSet_exists mEnv .persistent nftOwnerCodec 1 wOwnerA (fun _ => rfl)
  obtain ⟨e1, hSetNxt1, hCtxM2, _, hSignM2⟩ :=
    storageSet_exists m1 .persistent nftNextIdCodec () 2 (fun slot => by rw [hCtxM1]; rfl)
  have hMintOk : positionNftMint (.contract wCtrlId) mEnv wOwnerA = ok (1, e1) := by
    simp [positionNftMint, hCtrlM, hAuthM, hNextM, hSetOwn1, hSetNxt1]
  let e1A : EnvState := { e1 with state := { e1.state with auth := wInitAuth } }
  have hAuthA : HostBridge.requireAuth e1A (.contract wOwnerA) = ok e1A := by
    have hSignE1A : e1A.state.signedAuthorization = none := by
      change e1.state.signedAuthorization = none
      rw [hSignM2, hSignM1]; rfl
    exact ConcreteWitness.requireAuth_direct_invoker e1A wOwnerA hSignE1A rfl (by decide) rfl
  have hOwnE1A : HostBridge.storageGet e1A .persistent nftOwnerCodec 1 = ok (some wOwnerA) := by
    have hSlotNe : m1.ctx.storage.slot .persistent (nftOwnerCodec.encodeKey 1) ≠
        m1.ctx.storage.slot .persistent (nftNextIdCodec.encodeKey ()) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, nftOwnerCodec, nftNextIdCodec] at hK
    change HostBridge.storageGet e1 .persistent nftOwnerCodec 1 = ok (some wOwnerA)
    rw [HostBridge.storageGet_congr_slot (by rw [hCtxM2])
      (HostBridge.storageSet_preserves_other_slots hSetNxt1 _ hSlotNe),
      HostBridge.storageGet_after_set hSetOwn1 (nftOwnerCodec_roundtrip _)]
  have hNoDelE1A : HostBridge.storageGet e1A .persistent delegateCodec 1 = ok none := by
    have hSlotD_Nxt : m1.ctx.storage.slot .persistent (delegateCodec.encodeKey 1) ≠
        m1.ctx.storage.slot .persistent (nftNextIdCodec.encodeKey ()) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, delegateCodec, nftNextIdCodec] at hK
    have hSlotD_Own : mEnv.ctx.storage.slot .persistent (delegateCodec.encodeKey 1) ≠
        mEnv.ctx.storage.slot .persistent (nftOwnerCodec.encodeKey 1) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, delegateCodec, nftOwnerCodec] at hK
      exact absurd hK (by decide)
    have hNoDelM : HostBridge.storageGet mEnv .persistent delegateCodec 1 = ok none := by
      have hk3 : delegateCodec.encodeKey 1 ≠ SacContractBalance.key wLId := by
        simp [delegateCodec, SacContractBalance.key]
      have hk4 : delegateCodec.encodeKey 1 ≠ SacContractBalance.key wPId := by
        simp [delegateCodec, SacContractBalance.key]
      have hk5 : delegateCodec.encodeKey 1 ≠ nftControllerCodec.encodeKey () := by
        simp [delegateCodec, nftControllerCodec]
      simp [HostBridge.storageGet, Storage.get, Storage.has, Storage.hasContractData,
        Storage.enforce, Storage.Access.permits, Storage.Context.slot, Storage.valueAt,
        mEnv, emptyCtrlEnv, wBaseEnv, wBaseStore, wCtx, wStorageCtx, hk3, hk4, hk5]
    change HostBridge.storageGet e1 .persistent delegateCodec 1 = ok none
    rw [HostBridge.storageGet_congr_slot (by rw [hCtxM2])
      (HostBridge.storageSet_preserves_other_slots hSetNxt1 _ hSlotD_Nxt),
      HostBridge.storageGet_congr_slot (by rw [hCtxM1])
      (HostBridge.storageSet_preserves_other_slots hSetOwn1 _ hSlotD_Own),
      hNoDelM]
  let gA : DelegateGrantVal := { grantedBy := wOwnerA, delegates := [wDelegateD] }
  obtain ⟨e2, hSetDel, hCtxDel, hAuthDel, hSignDel⟩ :=
    storageSet_exists e1A .persistent delegateCodec 1 gA (fun slot => by rw [hCtxM2, hCtxM1]; rfl)
  have hAddOk : addDelegateFlow wOwnerA e1A 1 wDelegateD true = ok e2 := by
    simp [addDelegateFlow, hAuthA, hOwnE1A, getDelegates, hNoDelE1A, hSetDel, gA]
  have hAuthE2 : HostBridge.requireAuth e2 (.contract wOwnerA) = ok e2 := by
    have hAuthE : e2.state.auth = wInitAuth := by rw [hAuthDel]
    have hSignE : e2.state.signedAuthorization = none := by
      rw [hSignDel]; change e1.state.signedAuthorization = none; rw [hSignM2, hSignM1]; rfl
    exact ConcreteWitness.requireAuth_direct_invoker e2 wOwnerA hSignE
      (by rw [hAuthE]; rfl) (by decide) rfl
  have hOwnE2 : HostBridge.storageGet e2 .persistent nftOwnerCodec 1 = ok (some wOwnerA) := by
    have hSlotNe : e1A.ctx.storage.slot .persistent (nftOwnerCodec.encodeKey 1) ≠
        e1A.ctx.storage.slot .persistent (delegateCodec.encodeKey 1) := by
      intro h; have hK := congrArg (·.key) h
      simp [Storage.Context.slot, nftOwnerCodec, delegateCodec] at hK
      exact absurd hK (by decide)
    rw [HostBridge.storageGet_congr_slot (by rw [hCtxDel])
      (HostBridge.storageSet_preserves_other_slots hSetDel _ hSlotNe), hOwnE1A]
  obtain ⟨e3, hSetOwn2, _, _, _⟩ :=
    storageSet_exists e2 .persistent nftOwnerCodec 1 wOwnerB (fun slot => by rw [hCtxDel, hCtxM2, hCtxM1]; rfl)
  have hXferOk : positionNftTransfer wOwnerA wOwnerB e2 1 = ok e3 := by
    simp [positionNftTransfer, hAuthE2, hOwnE2, hSetOwn2]
  have hInv := nft_transfer_invalidates_prior_owner_delegates wOwnerA wOwnerB wDelegateD 1
    e1A e2 e3 (by decide) hAddOk hXferOk
  exact ⟨hMintNR, hBurnNR, hUpgNR, ⟨eDebt, hSetDebt, hDebtBurn⟩,
    ⟨e1, e2, e3, hMintOk, hAddOk, hXferOk, hInv.2.1, hInv.2.2.1 (by decide)⟩⟩

end ExtendedNonVacuity

end SorobanBridge.ControllerHost

#assert_module_standard_axioms
