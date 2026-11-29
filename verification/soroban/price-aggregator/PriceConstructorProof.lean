import PriceConstructorSpec

namespace LendingPriceAggregator.PriceConstructorProof

open SorobanLean.Host

theorem direct_constructor_call :
    LendingPriceAggregator.PriceConstructorSpec.direct_constructor_call := by
  intro registry _ ctx fuel maxChildDepth ledger args grants
  apply Transaction.step_error
  have valid : SymbolCodec.validateObject "__constructor".toByteArray =
      .ok "__constructor".toByteArray := rfl
  have reserved : "__constructor".startsWith "__" = true :=
    String.startsWith_string_iff.mpr ⟨"constructor".toList, rfl⟩
  simp only [LinkedLedger.runExport, String.toUTF8, valid, reserved, ↓reduceIte]
  rfl

end LendingPriceAggregator.PriceConstructorProof
