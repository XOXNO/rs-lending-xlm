import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerRecipientAdmission

#guard read_discriminant errors.FlashLoanError.InvalidFlashloanReceiver = 412#u32

/-- The shared generated Borrow and Withdraw guard rejects the Controller
or Pool as recipient. Other recipients leave the modeled context unchanged.
The source result represents InvalidFlashloanReceiver as an assertion. -/
def protocolRecipient : Prop :=
  ∀ env cache recipient controller,
    aeneas_soroban_shim.Env.current_contract_address env = ok controller →
    positions.recipient.require_external_recipient env cache recipient =
      if recipient = controller ∨ recipient = poolAddress then fail .assertionFailure else ok cache

theorem protocol_recipient : protocolRecipient := by
  intro env cache recipient controller current
  by_cases isController : recipient = controller <;>
    by_cases isPool : recipient = poolAddress <;>
    simp [positions.recipient.require_external_recipient, context.Context.cached_pool_address, current,
      core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
      aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq, isController, isPool, massert]
  simp_all

/-- A failed Controller-address read precedes recipient comparison. -/
theorem recipient_address_read_error {env cache recipient error}
    (read : aeneas_soroban_shim.Env.current_contract_address env = fail error) :
    positions.recipient.require_external_recipient env cache recipient = fail error := by
  simp [positions.recipient.require_external_recipient, context.Context.cached_pool_address, read]

end SourceBranches.ControllerRecipientAdmission
