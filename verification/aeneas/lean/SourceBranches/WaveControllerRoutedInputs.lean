import SourceBranches.WaveControllerRouterValidation

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerRoutedInputs

open aeneas_soroban_shim
open SourceBranches.WaveControllerRouterValidation (passthrough_exact)

#guard read_discriminant errors.GenericError.AssetsAreTheSame = 7#u32
#guard read_discriminant errors.CollateralError.InvalidPositionMode = 111#u32
#guard read_discriminant errors.StrategyError.ConvertStepsRequired = 500#u32

/-- Distinct hub markets of the same token forward the exact measured input
through the reached strategy swap wrapper, using an empty router payload. -/
def sameTokenCrossHub : Prop :=
  ∀ env caller (source destination : types.HubAssetKey) (measured : I128) (swap : Bytes),
    source.hub_id ≠ destination.hub_id →
    source.asset = destination.asset →
    (swap : List UInt8).isEmpty = true →
    routed_strategy.swap_tokens_or_passthrough env caller source.asset measured destination.asset swap =
      ok measured

theorem same_token_cross_hub : sameTokenCrossHub := by
  intro env caller source destination measured swap _differentHubs sameToken empty
  simp [routed_strategy.swap_tokens_or_passthrough, passthrough_exact, sameToken, empty]

/-- Every defined mode other than Multiply, Long, and Short is rejected by
the reached Multiply request validation. -/
def invalidPositionMode : Prop :=
  ∀ env collateral debt (mode : types.PositionMode) amount,
    mode ≠ .Multiply → mode ≠ .Long → mode ≠ .Short →
    multiply.validate_multiply_request env collateral debt mode amount = fail .panic

theorem invalid_position_mode : invalidPositionMode := by
  intro env collateral debt mode amount notMultiply notLong notShort
  cases mode <;> simp_all [multiply.validate_multiply_request]

/-- Long and Short reject equal underlying tokens before principal validation,
even when the two hub IDs differ. -/
def sameTokenLeverage : Prop :=
  ∀ env (collateral debt : types.HubAssetKey) mode amount,
    (mode = .Long ∨ mode = .Short) →
    collateral.asset = debt.asset →
    multiply.validate_multiply_request env collateral debt mode amount = fail .assertionFailure

theorem same_token_leverage : sameTokenLeverage := by
  intro env collateral debt mode amount leveraged sameToken
  rcases leveraged with rfl | rfl <;>
    simp [multiply.validate_multiply_request, core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
      Address.Insts.CoreCmpPartialEqAddress.eq, sameToken, massert]

/-- After a positive third-token payment is measured, an absent conversion
route is rejected before entering the external swap. -/
def thirdAssetMissingConversion : Prop :=
  ∀ env caller controller (collateral debt payment : types.HubAssetKey) (amount received : I128),
    0 < amount.val →
    Env.current_contract_address env = ok controller →
    payment_legs.transfer_amount_measured env payment.asset caller controller amount
      .AmountMustBePositive = ok received →
    payment.asset ≠ collateral.asset →
    payment.asset ≠ debt.asset →
    multiply.collect_initial_multiply_payment env caller collateral debt
      (some (payment, amount)) none = fail .panic

theorem third_asset_missing_conversion : thirdAssetMissingConversion := by
  intro env caller controller collateral debt payment amount received positive address measured
    notCollateral notDebt
  simp [multiply.collect_initial_multiply_payment, core.option.Option.as_ref,
    validation.require_positive_amount, massert, positive, address, measured,
    Address.Insts.CoreCmpPartialEqAddress.eq, notCollateral, notDebt]

end SourceBranches.WaveControllerRoutedInputs
