import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingPriceAggregator.PublicEntry

open SorobanLean.Host SorobanLean.Wasm

/-- A normal public call to the reserved constructor rejects before resolution
    or authorization. The deployment path has its own constructor semantics. -/
theorem direct_constructor_call (registry : LinkedLedger.Registry 28)
    (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (args : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal)) :
    Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth)
      ledger ⟨"__constructor", args, grants⟩ =
        (.error (.hostError 2 6), ledger) := by
  apply Transaction.step_error
  have valid : SymbolCodec.validateObject "__constructor".toByteArray =
      .ok "__constructor".toByteArray := rfl
  have reserved : "__constructor".startsWith "__" = true := by
    exact String.startsWith_string_iff.mpr ⟨"constructor".toList, rfl⟩
  simp only [LinkedLedger.runExport, String.toUTF8, valid, reserved, ↓reduceIte]
  rfl

end LendingPriceAggregator.PublicEntry

#audit_soroban_theorem LendingPriceAggregator.PublicEntry.direct_constructor_call

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Price Aggregator Wasm path")
  let .ok loaded := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Price Aggregator Wasm")
  unless loaded.core.exports.any (fun entry => entry.name == "__constructor" && entry.kind == .func) do
    throw (IO.userError "the Price Aggregator constructor export is absent")
  IO.println "Price Aggregator constructor export and audited public-call rejection checked."
