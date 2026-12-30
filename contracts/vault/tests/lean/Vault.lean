import SorobanLean.OpenZeppelin.FungibleVault

/- Model bounds for a single quote after pending dilution. A is the sum of idle
   assets and separately valued positions. S includes the accrued fee shares.
   These lemmas assume successful checked operations and an unchanged quote. -/
namespace XoxnoVault
open SorobanLean.OpenZeppelin.FungibleVault

theorem depositRedeem {A S a : Int} (o : Nat) (ha : 0 ≤ a) (hA : 0 ≤ A) (hS : 0 ≤ S) :
    previewRedeem A S o (previewDeposit A S o a) ≤ a := by
  unfold previewRedeem
  split
  · exact ha
  · exact ediv_le_of_le_mul (effectiveSupply_pos hS o) (previewDeposit_mul_le hA hS o ha)

theorem withdrawCovers {A S a : Int} (o : Nat) (ha : 0 ≤ a) (hA : 0 ≤ A) (hS : 0 ≤ S) :
    a ≤ previewRedeem A S o (previewWithdraw A S o a) := by
  have bound := le_previewWithdraw_mul hA hS o ha
  have pos := effectiveSupply_pos hS o
  unfold previewRedeem
  split
  · rename_i hz
    rw [hz, Int.zero_mul] at bound
    exact Int.le_of_mul_le_mul_right (by simpa using bound) pos
  · exact (Int.le_ediv_iff_mul_le pos).mpr bound

-- The exact-asset exit pays the specified net even after rounding its fee up.
theorem grossUp {net fee : Int} (hn : 0 ≤ net) (hf : 0 ≤ fee) (limit : fee ≤ 100) :
    let gross := mulDivCeilNonneg net 10000 (10000 - fee)
    gross - mulDivCeilNonneg gross fee 10000 = net := by
  let g := mulDivCeilNonneg net 10000 (10000 - fee)
  have ⟨hg, lo, hi⟩ := mulDivCeilNonneg_spec hn (show (0:Int) ≤ 10000 by decide)
    (show 0 < 10000 - fee by omega)
  have ⟨_, left, right⟩ := mulDivCeilNonneg_spec hg hf (show (0:Int) < 10000 by decide)
  change (g - 1) * (10000 - fee) < _ at lo
  rw [Int.sub_mul, Int.one_mul, Int.mul_sub] at lo
  rw [Int.mul_sub] at hi
  unfold g at lo
  omega

theorem splitConserves {total protocol partner : Int} (_hp : 0 ≤ protocol)
    (hr : protocol ≤ total) (hb : 0 ≤ partner) (hl : partner ≤ 10000) :
    let p := mulDivFloorNonneg (total - protocol) partner 10000
    let curator := total - protocol - p
    0 ≤ p ∧ 0 ≤ curator ∧ protocol + p + curator = total := by
  have h := mulDivFloorNonneg_nonneg (show 0 ≤ total - protocol by omega) hb
    (show (0:Int) < 10000 by decide)
  have l := ediv_le_of_le_mul (show (0:Int) < 10000 by decide)
    (Int.mul_le_mul_of_nonneg_left hl (show 0 ≤ total - protocol by omega))
  unfold mulDivFloorNonneg at *
  omega

theorem mintRedeem {A S shares : Int} (o : Nat) (hs : 0 ≤ shares)
    (hA : 0 ≤ A) (hS : 0 ≤ S) :
    previewRedeem A S o shares ≤ previewMint A S o shares := by
  unfold previewRedeem
  split
  · exact previewMint_nonneg hA hS o hs
  · exact ediv_le_of_le_mul (effectiveSupply_pos hS o) (le_previewMint_mul hA hS o hs)

-- Allocation checks use the pre-reallocation NAV. Later NAV changes are excluded.
theorem exposure {held delta assets cap bps : Int}
    (room : delta ≤ min cap (mulDivFloorNonneg assets bps 10000) - held) :
    held + delta ≤ cap ∧ (held + delta) * 10000 ≤ assets * bps := by
  have bound := ediv_mul_le (assets * bps) (show (0:Int) < 10000 by decide)
  unfold mulDivFloorNonneg at room
  omega

-- When net withdrawals use the gross-up, the partner gets at most the fee's
-- share value. The remaining shares cover at least the holder's net payment.
theorem exitCoverage {assets supply net fee : Int} (ha : 0 < assets) (hs : 0 ≤ supply)
    (hn : 0 ≤ net) (hf : 0 ≤ fee) :
    let burn := mulDivCeilNonneg (net + fee) supply assets
    let minted := mulDivFloorNonneg fee supply assets
    net * supply ≤ (burn - minted) * assets := by
  have burnBound := (mulDivCeilNonneg_spec (Int.add_nonneg hn hf) hs ha).2.2
  have feeBound := ediv_mul_le (fee * supply) ha
  rw [Int.add_mul] at burnBound
  dsimp only [mulDivFloorNonneg]
  rw [Int.sub_mul]
  omega

-- A gain above the virtual entry price leaves a residual even if the holder
-- burns the entire supply. This statement concerns the gross payout before fees.
theorem residualIffGain {A S : Int} (o : Nat) (hs : 0 < S) :
    previewRedeem A S o S < A ↔ S < A * virtualShares o := by
  have pos := effectiveSupply_pos (Int.le_of_lt hs) o
  unfold previewRedeem
  rw [ite_eq_right (by omega : S ≠ 0)]
  unfold mulDivFloorNonneg
  rw [Int.ediv_lt_iff_lt_mul pos]
  unfold effectiveAssets effectiveSupply
  rw [Int.mul_add, Int.mul_one, Int.mul_add, Int.mul_comm S A]
  omega

-- Marks fit above i128. A includes the virtual asset and S the management
-- dilution. No positive price can exceed WAD times the largest asset total.
theorem markBound {A S V W : Int} (ha : 0 ≤ A) (hs : 0 ≤ S)
    (hv : 0 < V) (hw : 0 ≤ W) :
    W * V * A / (S + V) ≤ W * A := by
  apply ediv_le_of_le_mul (by omega : 0 < S + V)
  rw [Int.mul_right_comm W V A]
  exact Int.mul_le_mul_of_nonneg_left (by omega) (Int.mul_nonneg hw ha)

-- For a nonnegative baseline below the current price, the positive gain
-- product is bounded before division. Its quotient fits the asset domain.
theorem gainBound {A S V W M : Int} (hs : 0 ≤ S) (hv : 0 < V)
    (hw : 0 < W) (hm : 0 ≤ M) (h : M ≤ W * V * A / (S + V)) :
    let gain := W * V * A / (S + V) - M
    gain * S ≤ W * V * A ∧ gain * S / (W * V) ≤ A := by
  let price := W * V * A / (S + V)
  have hp : M ≤ price := h
  have limit : price * (S + V) ≤ W * V * A :=
    (Int.le_ediv_iff_mul_le (by omega : 0 < S + V)).mp (Int.le_refl _)
  have product : (price - M) * S ≤ W * V * A :=
    Int.le_trans (Int.mul_le_mul_of_nonneg_right (by omega : price - M ≤ price) hs)
      (Int.le_trans (Int.mul_le_mul_of_nonneg_left (by omega : S ≤ S + V)
        (by omega : 0 ≤ price)) limit)
  exact ⟨product, ediv_le_of_le_mul (Int.mul_pos hw hv) (by rwa [Int.mul_comm A])⟩

-- The two relevant signed I256 intermediate products have ample headroom.
theorem markProductsFit :
    (10 : Int)^18 * 10^10 * (2^127 - 1) < 2^255 ∧
    (10 : Int)^18 * (2^127 - 1) * 5000 * (366 * 86400) < 2^255 := by decide

#assert_module_standard_axioms
end XoxnoVault
