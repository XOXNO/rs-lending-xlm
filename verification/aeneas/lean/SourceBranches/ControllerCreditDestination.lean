import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas
open controller_aeneas.positions.liquidation.receiver_guards

namespace SourceBranches.ControllerCreditDestination

/-- An equal target and nonzero requested receiver reject before the
mandatory receiver load. Distinct IDs reach that load unchanged. -/
def distinctCreditReceiver : Prop :=
  ∀ env (target requested : U64) (loadReceiver : Result Unit),
    (do
      require_distinct env target requested
      loadReceiver) =
    if requested = target then fail .assertionFailure else loadReceiver

theorem distinct_credit_receiver : distinctCreditReceiver := by
  intro env target requested loadReceiver
  by_cases same : requested = target <;> simp [require_distinct, massert, same]

/-- After receiver loading, the spoke guard runs first. Only the matching
spoke and Normal mode can reach the entitlement continuation. -/
def creditReceiverAttributes : Prop :=
  ∀ env (target receiver : U32) (mode : types.PositionMode) (continueWith : Result Unit),
    (do
      require_same_spoke env target receiver
      require_normal_mode env mode
      continueWith) =
    if receiver = target then
      match mode with
      | .Normal => continueWith
      | .Multiply | .Long | .Short => fail .assertionFailure
    else fail .assertionFailure

theorem credit_receiver_attributes : creditReceiverAttributes := by
  intro env target receiver mode continueWith
  by_cases same : receiver = target <;> cases mode <;>
    simp [require_same_spoke, require_normal_mode,
      types.PositionMode.Insts.CoreCmpPartialEqPositionMode.eq,
      types.PositionMode.read_discriminant, massert, same]

end SourceBranches.ControllerCreditDestination
