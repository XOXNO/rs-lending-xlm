import SourceBranches.ControllerRouterNext

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.WaveControllerRouterRefund

open aeneas_soroban_shim
open SourceBranches.ControllerRouterNext (remaining_router_input_exact)

/-- A router that spends at most the authorized amount refunds exactly the
unspent amount from the supplied token client to the caller's beneficiary.
A zero remainder leaves the token client untouched. -/
def unspentRouterInput : Prop :=
  ∀ env asset controller beneficiary (amount before after : I128),
    after.val ≤ before.val →
    before.val - after.val ≤ I128.max →
    before.val - after.val ≤ amount.val →
    ∃ leftover : I128,
      leftover.val = amount.val - (before.val - after.val) ∧
      0 ≤ leftover.val ∧ leftover.val ≤ amount.val ∧
      router_refund.refund_router_input env (env, asset) controller beneficiary amount before after =
        if 0 < leftover.val then
          token.Client.transfer (env, asset) controller beneficiary leftover
        else ok ()

theorem unspent_router_input : unspentRouterInput := by
  intro env asset controller beneficiary amount before after nonincreasing fits within
  obtain ⟨unused, result, exactAmount, nonnegative, bounded⟩ :
      ∃ unused, router_input.remaining_router_input env amount before after = ok unused ∧
        unused.val = amount.val - (before.val - after.val) ∧ 0 ≤ unused.val ∧
        unused.val ≤ amount.val := by
    simpa [not_lt.mpr nonincreasing, not_lt.mpr fits, not_lt.mpr within] using
      remaining_router_input_exact env amount before after
  refine ⟨unused, exactAmount, nonnegative, bounded, ?_⟩
  simp [router_refund.refund_router_input, result, IScalar.lt_equiv]

end SourceBranches.WaveControllerRouterRefund
