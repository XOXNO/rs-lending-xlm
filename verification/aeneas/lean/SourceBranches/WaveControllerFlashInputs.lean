import ControllerAeneas.Proofs.SupplyRefresh

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)

namespace SourceBranches.WaveControllerFlashInputs

open aeneas_soroban_shim

/-- After the nonempty check and the limits read, an oversized collateral
vector fails in the extracted validator before its loop. -/
def collateralVectorLimit : Prop :=
  ∀ env cache account collateral rest limits size,
    storage.get_position_limits env = ok limits →
    Vec.len (collateral :: rest : List (types.HubAssetKey × I128)) = ok size →
    limits.max_supply_positions.val < size.val →
    flash_inputs.validate_collaterals env cache account (collateral :: rest) =
      fail .assertionFailure

theorem collateral_vector_limit : collateralVectorLimit := by
  intro env cache account collateral rest limits size read len oversized
  have exceeds := Nat.not_le_of_lt oversized
  simp [flash_inputs.validate_collaterals, validation.require_non_empty_payments,
    Vec.is_empty, read, len, exceeds, massert]

/-- The refund vector limit is checked before any refund token is decoded. -/
def refundVectorLimit : Prop :=
  ∀ env cache spoke hub collaterals refunds limits size,
    storage.get_position_limits env = ok limits →
    Vec.len refunds = ok size →
    limits.max_supply_positions.val < size.val →
    flash_inputs.validate_refund_assets env cache spoke hub collaterals refunds =
      fail .assertionFailure

theorem refund_vector_limit : refundVectorLimit := by
  intro env cache spoke hub collaterals refunds limits size read len oversized
  have exceeds := Nat.not_le_of_lt oversized
  simp [flash_inputs.validate_refund_assets, read, len, exceeds, massert]

/-- At the reached collateral loop row, a negative minimum fails before
testing that token's membership or supply eligibility. -/
def negativeCollateralMinimum : Prop :=
  ∀ env account key (amount : I128) rest cache seen positive,
    amount.val < 0 →
    flash_inputs.validate_collaterals_loop.body env account ((key, amount) :: rest)
      cache seen positive = fail .assertionFailure

theorem negative_collateral_minimum : negativeCollateralMinimum := by
  intro env account key amount rest cache seen positive negative
  have rejects : ¬ 0 ≤ amount.val := by omega
  simp [flash_inputs.validate_collaterals_loop.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, validation.require_nonneg_amount,
    rejects, massert]

/-- A nonnegative collateral row rejects a previously seen token address,
independently of the row's hub. -/
def duplicateCollateralToken : Prop :=
  ∀ env account key (amount : I128) rest cache seen positive,
    0 ≤ amount.val →
    Map.contains_key seen key.asset = ok true →
    flash_inputs.validate_collaterals_loop.body env account ((key, amount) :: rest)
      cache seen positive = fail .assertionFailure

theorem duplicate_collateral_token : duplicateCollateralToken := by
  intro env account key amount rest cache seen positive nonnegative duplicate
  simp [flash_inputs.validate_collaterals_loop.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, validation.require_nonneg_amount,
    Address.Insts.CoreCloneClone.clone, nonnegative, duplicate, massert]

/-- The reached refund row rejects a duplicate before listing or scanning
the collateral vector. -/
def duplicateRefundToken : Prop :=
  ∀ spoke hub collaterals asset rest cache seen,
    Map.contains_key seen asset = ok true →
    flash_inputs.validate_refund_assets_loop0.body spoke hub collaterals (asset :: rest)
      cache seen = fail .assertionFailure

theorem duplicate_refund_token : duplicateRefundToken := by
  intro spoke hub collaterals asset rest cache seen duplicate
  simp [flash_inputs.validate_refund_assets_loop0.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    Address.Insts.CoreCloneClone.clone, duplicate, massert]

/-- After the preceding refund guards and listing, each reached
collateral row rejects overlap by token address. -/
def refundCollateralOverlap : Prop :=
  ∀ refund (collateral : types.HubAssetKey) amount rest,
    refund = collateral.asset →
    flash_inputs.validate_refund_assets_loop0_loop0.body refund ((collateral, amount) :: rest) =
      fail .assertionFailure

theorem refund_collateral_overlap : refundCollateralOverlap := by
  intro refund collateral amount rest overlap
  subst refund
  simp [flash_inputs.validate_refund_assets_loop0_loop0.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    Address.Insts.CoreCmpPartialEqAddress.eq, massert]

open ControlFlow

private theorem collateral_body_flag (env : Env) (account : types.Account)
    (collateral : types.HubAssetKey × I128) (rest : List (types.HubAssetKey × I128))
    (cache : context.Context) (seen : Map Address Bool) (positive : Bool) {step}
    (returned : flash_inputs.validate_collaterals_loop.body env account (collateral :: rest)
      cache seen positive = ok step) :
    ∃ nextCache nextSeen,
      step = cont (rest, nextCache, nextSeen, positive || decide (0 < collateral.2.val)) := by
  rcases collateral with ⟨key, amount⟩
  simp only [flash_inputs.validate_collaterals_loop.body,
    VecIter.Insts.CoreIterTraitsIteratorIterator.next, Address.Insts.CoreCloneClone.clone,
    bind_ok] at returned
  obtain ⟨⟨⟩, _, returned⟩ := returned_from_bind returned
  obtain ⟨_, _, returned⟩ := returned_from_bind returned
  obtain ⟨⟨⟩, _, returned⟩ := returned_from_bind returned
  obtain ⟨flag, flagCheck, returned⟩ := returned_from_bind returned
  obtain ⟨nextCache, _, returned⟩ := returned_from_bind returned
  obtain ⟨nextSeen, _, returned⟩ := returned_from_bind returned
  have flagEq : flag = (positive || decide (0 < amount.val)) := by
    by_cases amountPositive : 0 < amount.val <;>
      simpa [amountPositive] using flagCheck.symm
  exact ⟨nextCache, nextSeen, by simpa [flagEq] using returned.symm⟩

/-- The bit returned by the full collateral loop is exactly the disjunction
of the incoming bit and the positivity of every processed minimum. -/
theorem collateral_loop_flag (env : Env) (account : types.Account)
    (collaterals : List (types.HubAssetKey × I128))
    (cache : context.Context) (seen : Map Address Bool) (positive : Bool)
    {out : context.Context × types.Account × Bool}
    (returned : flash_inputs.validate_collaterals_loop collaterals env cache account seen
      positive = ok out) :
    out.2.2 = (positive || collaterals.any fun item => decide (0 < item.2.val)) := by
  induction collaterals generalizing cache seen positive with
  | nil =>
    unfold flash_inputs.validate_collaterals_loop at returned
    rw [loop] at returned
    simp [flash_inputs.validate_collaterals_loop.body,
      VecIter.Insts.CoreIterTraitsIteratorIterator.next] at returned
    subst out
    simp
  | cons collateral rest ih =>
    unfold flash_inputs.validate_collaterals_loop at returned
    rw [loop] at returned
    obtain ⟨step, body, returned⟩ := returned_from_bind returned
    obtain ⟨nextCache, nextSeen, rfl⟩ :=
      collateral_body_flag env account collateral rest cache seen positive body
    simpa [Bool.or_assoc] using ih nextCache nextSeen
      (positive || decide (0 < collateral.2.val)) returned

/-- With successful earlier reads and row validation, all nonpositive
minimums fail the post-loop collateral requirement before entry gating. -/
def noPositiveCollateralMinimum : Prop :=
  ∀ env cache account collateral rest limits size out,
    storage.get_position_limits env = ok limits →
    Vec.len (collateral :: rest : List (types.HubAssetKey × I128)) = ok size →
    size.val ≤ limits.max_supply_positions.val →
    flash_inputs.validate_collaterals_loop (collateral :: rest) env cache account [] false =
      ok out →
    ((collateral :: rest).any fun item => decide (0 < item.2.val)) = false →
    flash_inputs.validate_collaterals env cache account (collateral :: rest) =
      fail .assertionFailure

theorem no_positive_collateral_minimum : noPositiveCollateralMinimum := by
  intro env cache account collateral rest limits size out read len within loopReturned noPositive
  have flag := collateral_loop_flag env account (collateral :: rest) cache [] false loopReturned
  have falseFlag : out.2.2 = false := by simpa [noPositive] using flag
  rcases out with ⟨nextCache, nextAccount, positive⟩
  change positive = false at falseFlag
  subst positive
  simp [flash_inputs.validate_collaterals, validation.require_non_empty_payments,
    Vec.is_empty, read, len, within, Map.new, Vec.iter, loopReturned, massert]

end SourceBranches.WaveControllerFlashInputs
