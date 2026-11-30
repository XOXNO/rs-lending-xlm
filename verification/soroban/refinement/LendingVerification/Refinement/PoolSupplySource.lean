import PoolAeneas.Proofs.SupplyVertical
import LendingVerification.Refinement.ProofAudit

/-!
# Pool Supply source semantics

This is the first production-source instance of the refinement overlay.  It
does not claim Wasm or endpoint credit: the strict artifact refinement and the
linked Controller-to-Pool theorem remain separate obligations.

The model names the generated Aeneas function directly.  The initial contract
is deliberately narrow and non-vacuous: it covers the first reachable Pool
Supply rejection, a negative amount, and fixes its exact Aeneas error.  Further
branches extend this same model rather than introducing offset-specific models.
-/

namespace LendingVerification.Refinement.PoolSupplySource

open Aeneas Aeneas.Std Result
open LendingVerification.Refinement

structure Input where
  env : pool_aeneas.aeneas_pool_shim.Env
  entry : pool_aeneas.types.pool.PoolSupplyEntry

abbrev Output :=
  pool_aeneas.types.pool.PoolPositionMutation ×
    pool_aeneas.types.pool.MarketStateSnapshot

inductive Failure where
  | rust (cause : Error)
  | diverged
  deriving Repr

/-- Total observation of the Aeneas interaction tree.  Pool Supply's modeled
host failures are `vis (.fail cause)`, while a divergent tree remains distinct
from every Rust failure. -/
def observeResult (result : Result Output) : PureResult Failure Output :=
  match result.match with
  | .ok value => .ok value
  | .div => .error .diverged
  | .vis (.fail cause) _ => .error (.rust cause)

/-- Readable source model used by every Pool Supply refinement branch. -/
def model (input : Input) : PureResult Failure Output :=
  observeResult (pool_aeneas.ops.supply.apply input.env input.entry)

private def negativeOne : Std.I128 :=
  Std.I128.ofIntCore (-1) (by decide)

private theorem negativeOne_val : negativeOne.val = -1 := by
  exact Std.I128.ofInt_val_eq (by decide)

/-- Concrete reachability witness for the negative-amount source branch. -/
def negativeAmountWitness : Input :=
  { env := ()
    entry :=
      { action :=
        { position := { scaled_amount := 0#i128 }
          amount := negativeOne
          hub_asset := { hub_id := 0#u32, asset := 0 } } } }

/-- Exact first-error specification for every negative Pool Supply amount. -/
def negativeAmountSpec : PureFnSpec Input Failure Output where
  pre := fun input => input.entry.action.amount.val < 0
  success := fun _ _ => False
  failure := fun _ cause => cause = .rust .assertionFailure
  pre_nonempty := ⟨negativeAmountWitness, by
    rw [show negativeAmountWitness.entry.action.amount = negativeOne from rfl,
      negativeOne_val]
    norm_num
  ⟩

theorem model_negative_amount_satisfies :
    PureFnSpec.Satisfies model negativeAmountSpec := by
  intro input negative
  have rejected := PoolAeneas.Proofs.supply_rejects_negative_amount_first
    input.env input.entry negative
  simp only [model, observeResult, rejected, Result.match.fail,
    negativeAmountSpec]

/-- State-shaped source model used by `WasmFunction.RefinesWithoutResource`.
The Aeneas Pool environment models this first rejection before any effect, so
the abstract state is unchanged. -/
def effectModel (input : Input) (state : Unit) :
    EffectResult Unit Failure Output :=
  (model input).lift state

def negativeAmountEffectSpec : FnSpec Input Unit Failure Output :=
  negativeAmountSpec.effectSpec

theorem effect_model_negative_amount_satisfies :
    FnSpec.Satisfies effectModel negativeAmountEffectSpec :=
  PureFnSpec.lift_satisfies model_negative_amount_satisfies

#audit_lending_effect_fn_theorem
  LendingVerification.Refinement.PoolSupplySource.effect_model_negative_amount_satisfies
  for LendingVerification.Refinement.PoolSupplySource.effectModel
  against LendingVerification.Refinement.PoolSupplySource.negativeAmountEffectSpec

end LendingVerification.Refinement.PoolSupplySource
