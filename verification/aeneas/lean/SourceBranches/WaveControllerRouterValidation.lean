import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerRouterValidation

open aeneas_soroban_shim

/-- The shared router admission checks positive input before requiring route
bytes. A successful result allows the caller to reach the router setup. -/
theorem router_input_exact (env : Env) (amount : I128) (swap : Bytes) :
    router_validation.require_router_input env amount swap =
      (if 0 < amount.val ∧ (swap : List UInt8).isEmpty = false
       then ok () else fail .assertionFailure) := by
  by_cases positive : 0 < amount.val <;>
    simp [router_validation.require_router_input, validation.require_positive_amount,
      Bytes.is_empty, massert, positive]

/-- At a router-backed call with positive input, empty route bytes fail
before the router address or either balance is read. -/
def emptyExternalRoute : Prop :=
  ∀ env (amount : I128) (swap : Bytes),
    0 < amount.val → (swap : List UInt8).isEmpty = true →
    router_validation.require_router_input env amount swap = fail .assertionFailure

theorem empty_external_route : emptyExternalRoute := by
  intro env amount swap positive empty
  simp [router_input_exact, positive, empty]

/-- The shared token comparison chooses the router branch for distinct
tokens and requires empty route bytes before same-token passthrough. -/
theorem passthrough_exact (env : Env) (tokenIn tokenOut : Address) (swap : Bytes) :
    router_validation.use_passthrough env tokenIn tokenOut swap =
      (if tokenIn = tokenOut then
        if (swap : List UInt8).isEmpty then ok true else fail .assertionFailure
       else ok false) := by
  cases swap <;> by_cases same : tokenIn = tokenOut <;>
    simp [router_validation.use_passthrough, Address.Insts.CoreCmpPartialEqAddress.eq,
      Bytes.is_empty, massert, same]

/-- At the shared route split, same-token inputs cannot carry a nonempty
swap payload. -/
def sameTokenNonemptyRoute : Prop :=
  ∀ env (tokenIn tokenOut : Address) (swap : Bytes),
    tokenIn = tokenOut → (swap : List UInt8).isEmpty = false →
    router_validation.use_passthrough env tokenIn tokenOut swap = fail .assertionFailure

theorem same_token_nonempty_route : sameTokenNonemptyRoute := by
  intro env tokenIn tokenOut swap same nonempty
  simp [passthrough_exact, same, nonempty]

/-- Once reached after the router and refund stage, a successful balance
measurement determines the exact returned amount or nonpositive rejection. -/
theorem router_output_exact (env : Env) (tokenOut controller : Address)
    (before received : I128)
    (holder : Env.current_contract_address env = ok controller)
    (measured : payment_legs.balance_delta_since env tokenOut controller before = ok received) :
    router_validation.verify_router_output env tokenOut before =
      (if 0 < received.val then ok received else fail .assertionFailure) := by
  by_cases positive : 0 < received.val <;>
    simp [router_validation.verify_router_output, holder, measured, massert, positive]

/-- A nonpositive measured output fails at the shared output guard following
a successful measurement. -/
def routerOutputMissing : Prop :=
  ∀ env tokenOut controller before (received : I128),
    Env.current_contract_address env = ok controller →
    payment_legs.balance_delta_since env tokenOut controller before = ok received →
    received.val ≤ 0 →
    router_validation.verify_router_output env tokenOut before = fail .assertionFailure

theorem router_output_missing : routerOutputMissing := by
  intro env tokenOut controller before received holder measured nonpositive
  have rejects : ¬ 0 < received.val := by omega
  simp [router_output_exact env tokenOut controller before received holder measured, rejects]

end SourceBranches.WaveControllerRouterValidation
