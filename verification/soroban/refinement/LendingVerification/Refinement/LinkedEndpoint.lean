import SorobanLean.Host.LinkedLedger
import LendingVerification.Refinement.EndpointSpec

namespace LendingVerification.Refinement.LinkedEndpoint

open SorobanLean.Host
open SorobanLean.Wasm

def execute (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel maxChildDepth : Nat) (request : Input → GuestLedger.Request) :
    Input → GuestLedger.LedgerState →
      EndpointExecution Trap GuestLedger.Invocation GuestLedger.LedgerState :=
  fun input ledger =>
    Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth)
      ledger (request input)

def Satisfies (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel maxChildDepth : Nat) (request : Input → GuestLedger.Request)
    (spec : EndpointSpec Input GuestLedger.LedgerState Trap
      GuestLedger.Invocation Branch Key Cell) : Prop :=
  EndpointSpec.Satisfies
    (execute registry ctx fuel maxChildDepth request) spec

theorem satisfies_of_exact_execution
    {Input Branch Key Cell : Type} {protocol : UInt32}
    {registry : LinkedLedger.Registry protocol} {ctx : GuestLedger.Context}
    {fuel maxChildDepth : Nat} {request : Input → GuestLedger.Request}
    {spec : EndpointSpec Input GuestLedger.LedgerState Trap
      GuestLedger.Invocation Branch Key Cell}
    (exact : ∀ input ledger, spec.reachable input ledger →
      execute registry ctx fuel maxChildDepth request input ledger =
        spec.expected input ledger) :
    Satisfies registry ctx fuel maxChildDepth request spec :=
  exact

theorem Satisfies.branch
    {Input Branch Key Cell : Type} {protocol : UInt32}
    {registry : LinkedLedger.Registry protocol} {ctx : GuestLedger.Context}
    {fuel maxChildDepth : Nat} {request : Input → GuestLedger.Request}
    {spec : EndpointSpec Input GuestLedger.LedgerState Trap
      GuestLedger.Invocation Branch Key Cell} {branch : Branch}
    (holds : Satisfies registry ctx fuel maxChildDepth request spec)
    (listed : branch ∈ spec.branches) :
    EndpointSpec.SatisfiesBranch
      (execute registry ctx fuel maxChildDepth request) spec branch :=
  (EndpointSpec.satisfies_iff_all_branches _ _).1 holds branch listed

theorem Satisfies.error_and_rollback
    {Input Branch Key Cell : Type} {protocol : UInt32}
    {registry : LinkedLedger.Registry protocol} {ctx : GuestLedger.Context}
    {fuel maxChildDepth : Nat} {request : Input → GuestLedger.Request}
    {spec : EndpointSpec Input GuestLedger.LedgerState Trap
      GuestLedger.Invocation Branch Key Cell}
    {input : Input} {ledger : GuestLedger.LedgerState} {error : Trap}
    (holds : Satisfies registry ctx fuel maxChildDepth request spec)
    (reachable : spec.reachable input ledger)
    (expectedError : (spec.expected input ledger).1 = .error error) :
    execute registry ctx fuel maxChildDepth request input ledger =
      (.error error, ledger) :=
  EndpointSpec.Satisfies.error_and_rollback holds reachable expectedError

end LendingVerification.Refinement.LinkedEndpoint
