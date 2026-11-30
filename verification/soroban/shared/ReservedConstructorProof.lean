import PriceConstructorProof
import ReservedConstructorSpec

namespace LendingVerification.ReservedConstructorProof

theorem controller : ReservedConstructorSpec.controller := by
  intro registry exactBytes ctx fuel maxChildDepth ledger args grants _
  exact LendingPriceAggregator.PriceConstructorProof.direct_constructor_call
    registry exactBytes ctx fuel maxChildDepth ledger args grants

theorem pool : ReservedConstructorSpec.pool := by
  intro registry exactBytes ctx fuel maxChildDepth ledger args grants _
  exact LendingPriceAggregator.PriceConstructorProof.direct_constructor_call
    registry exactBytes ctx fuel maxChildDepth ledger args grants

theorem positionNft : ReservedConstructorSpec.positionNft := by
  intro registry exactBytes ctx fuel maxChildDepth ledger args grants _
  exact LendingPriceAggregator.PriceConstructorProof.direct_constructor_call
    registry exactBytes ctx fuel maxChildDepth ledger args grants

end LendingVerification.ReservedConstructorProof
