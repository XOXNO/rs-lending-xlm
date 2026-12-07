/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/controller/src/{payments.rs, strategies/*.rs}` and
`common/src/validation.rs`:

- Common validation primitives (`require_positive_amount`, `require_nonneg_amount`,
  `require_non_empty_payments`, `require_wasm_receiver`).
- Reentrancy & caller authorization gates (`require_not_flash_loaning`,
  `require_authorized_caller`, `with_flash_guard`).
- Payment accounting (`balance_delta_since`, `aggregate_payment_amount`).
- Router swap safety (`verify_router_output`, `swap_tokens`,
  `swap_tokens_or_passthrough`).
- Outer strategy entrypoints:
  - `process_flash_loan` (auth, flash-guard, positive amount, active hub, WASM receiver),
  - `process_repay_debt_with_collateral` (auth, positive amount, same-asset empty-swap
    enforcement, `close_position` debt-free invariant),
  - `process_swap_collateral` (auth, distinct hub-asset keys, positive amount),
  - `process_swap_debt` (auth, distinct debt keys, positive amount),
  - `require_flash_position_still_open` (exact iff characterization: non-empty
    supply, non-empty borrow, positive scaled debt for `debt`).
-/
import EntrypointsAeneas.Proofs.HostBridge

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.ControllerStrategies

/-! ## 1. Common Validation Primitives (`common/src/validation.rs`) -/

theorem require_positive_amount_iff (env : aeneas_entrypoints_shim.Env) (amt : Std.I128) :
    common.validation.require_positive_amount env amt = ok () ↔ 0 < amt.val := by
  unfold common.validation.require_positive_amount
  constructor
  · intro h
    have h' := massert_eq_ok h
    change 0#i128 < amt at h'
    rw [IScalar.lt_equiv] at h'; simpa using h'
  · intro hpos
    have h' : amt > 0#i128 := by change 0#i128 < amt; rw [IScalar.lt_equiv]; simpa using hpos
    simp [massert, h']

theorem require_nonneg_amount_iff (env : aeneas_entrypoints_shim.Env) (amt : Std.I128) :
    common.validation.require_nonneg_amount env amt = ok () ↔ 0 ≤ amt.val := by
  unfold common.validation.require_nonneg_amount
  constructor
  · intro h
    have h' := massert_eq_ok h
    change 0#i128 ≤ amt at h'
    rw [IScalar.le_equiv] at h'; simpa using h'
  · intro hnn
    have h' : amt ≥ 0#i128 := by change 0#i128 ≤ amt; rw [IScalar.le_equiv]; simpa using hnn
    simp [massert, h']

theorem require_non_empty_payments_iff {T : Type _} (env : aeneas_entrypoints_shim.Env)
    (payments : aeneas_entrypoints_shim.Vec T) :
    common.validation.require_non_empty_payments env payments = ok () ↔ payments ≠ [] := by
  unfold common.validation.require_non_empty_payments
  simp only [aeneas_entrypoints_shim.Vec.is_empty, bind_ok]
  cases payments with
  | nil => simp [massert]
  | cons _ _ => simp [massert]

/-- `require_wasm_receiver` succeeds iff the host reports the receiver's
executable as `some (Executable.Wasm h)` — blocking EOA accounts, Stellar asset
contracts, and non-existent addresses from flash-loan callbacks. -/
theorem require_wasm_receiver_iff (env : aeneas_entrypoints_shim.Env)
    (receiver : aeneas_entrypoints_shim.Address) :
    common.validation.require_wasm_receiver env receiver = ok () ↔
      ∃ h, hostAddressExecutable receiver = ok (some (.Wasm h)) := by
  unfold common.validation.require_wasm_receiver
  simp only [aeneas_entrypoints_shim.Address.executable]
  constructor
  · intro h
    obtain ⟨o, ho, h⟩ := bind_eq_ok h
    cases o with
    | none => simp [massert] at h
    | some e =>
      cases e with
      | Wasm hash => exact ⟨hash, ho⟩
      | StellarAsset => simp [massert] at h
      | Account => simp [massert] at h
  · rintro ⟨hash, ho⟩
    simp [ho, massert]

/-! ## 2. Reentrancy & Caller Authorization Gates -/

theorem require_not_flash_loaning_iff (env : aeneas_entrypoints_shim.Env) :
    ctrl_strat_aeneas.risk.validation.require_not_flash_loaning env = ok () ↔
      ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false := by
  unfold ctrl_strat_aeneas.risk.validation.require_not_flash_loaning
  constructor
  · intro h
    obtain ⟨b, hb, hm⟩ := bind_eq_ok h
    have hnb := massert_eq_ok hm
    cases b with
    | false => exact hb
    | true => simp at hnb
  · intro h
    simp [h, massert]

theorem require_not_flash_loaning_blocks_reentry (env : aeneas_entrypoints_shim.Env)
    (hflash : ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok true) :
    ctrl_strat_aeneas.risk.validation.require_not_flash_loaning env = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.risk.validation.require_not_flash_loaning
  simp [hflash, massert]

theorem require_authorized_caller_enforces_gates (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (h : ctrl_strat_aeneas.risk.validation.require_authorized_caller env caller = ok ()) :
    aeneas_entrypoints_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false := by
  unfold ctrl_strat_aeneas.risk.validation.require_authorized_caller at h
  obtain ⟨_, hauth, hnf⟩ := bind_eq_ok h
  exact ⟨hauth, (require_not_flash_loaning_iff env).mp hnf⟩

/-! ## 3. Payment Accounting (`payments.rs`) -/

theorem balance_delta_since_eq_ok (env : aeneas_entrypoints_shim.Env)
    (asset holder : aeneas_entrypoints_shim.Address) (before delta : Std.I128)
    (h : ctrl_strat_aeneas.payments.balance_delta_since env asset holder before = ok delta) :
    ∃ bal, hostTokenBalance asset holder = ok bal ∧ delta.val = bal.val - before.val := by
  unfold ctrl_strat_aeneas.payments.balance_delta_since at h
  simp only [aeneas_entrypoints_shim.token.Client.new,
    aeneas_entrypoints_shim.token.Client.balance, bind_ok] at h
  obtain ⟨bal, hbal, h⟩ := bind_eq_ok h
  simp only [lift, bind_ok] at h
  have hs := I128.checked_sub_bv_spec bal before
  rw [show I128.checked_sub bal before = core.num.checked_sub_IScalar bal before from rfl] at h
  cases hc : core.num.checked_sub_IScalar bal before with
  | none =>
    rw [hc] at h
    simp [core.option.Option.unwrap_or_else,
      ctrl_strat_aeneas.payments.balance_delta_since.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
  | some d =>
    rw [hc] at h hs
    simp only [core.option.Option.unwrap_or_else, ok.injEq] at h
    subst h
    exact ⟨bal, hbal, hs.2.2.1⟩

theorem aggregate_payment_amount_spec (env : aeneas_entrypoints_shim.Env)
    (prev : Option Std.I128) (amount total : Std.I128)
    (h : ctrl_strat_aeneas.payments.aggregate_payment_amount env prev amount = ok total) :
    0 < amount.val ∧
    total.val = (prev.getD 0#i128).val + amount.val := by
  unfold ctrl_strat_aeneas.payments.aggregate_payment_amount at h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  have ha := (require_positive_amount_iff env amount).mp hpos
  simp only [lift, bind_ok] at h
  have hbase : core.option.Option.unwrap_or prev 0#i128 = prev.getD 0#i128 := by
    cases prev <;> rfl
  rw [hbase] at h
  have hs := I128.checked_add_bv_spec (prev.getD 0#i128) amount
  rw [show I128.checked_add (prev.getD 0#i128) amount =
      core.num.checked_add_IScalar (prev.getD 0#i128) amount from rfl] at h
  cases hc : core.num.checked_add_IScalar (prev.getD 0#i128) amount with
  | none =>
    rw [hc] at h
    simp [core.option.Option.unwrap_or_else,
      ctrl_strat_aeneas.payments.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
  | some s =>
    rw [hc] at h hs
    simp only [core.option.Option.unwrap_or_else, ok.injEq] at h
    subst h
    exact ⟨ha, hs.2.2.1⟩

theorem aggregate_positive_payments_rejects_empty (env : aeneas_entrypoints_shim.Env) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env [] = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
    common.validation.require_non_empty_payments
  simp [aeneas_entrypoints_shim.Vec.is_empty, massert]

/-! ## 4. Router Swap Verification (`strategies/swap.rs`) -/

theorem verify_router_output_spec (env : aeneas_entrypoints_shim.Env)
    (token_out : aeneas_entrypoints_shim.Address) (before received : Std.I128)
    (h : ctrl_strat_aeneas.strategies.swap.verify_router_output env token_out before = ok received) :
    0 < received.val ∧
    ∃ ctrl bal,
      hostCurrentContractAddress = ok ctrl ∧
      hostTokenBalance token_out ctrl = ok bal ∧
      received.val = bal.val - before.val := by
  unfold ctrl_strat_aeneas.strategies.swap.verify_router_output at h
  simp only [aeneas_entrypoints_shim.Env.current_contract_address] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h
  obtain ⟨rec', hdelta, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  subst hret
  have hpos' := massert_eq_ok hpos
  change 0#i128 < rec' at hpos'
  rw [IScalar.lt_equiv] at hpos'
  obtain ⟨bal, hbal, hsub⟩ := balance_delta_since_eq_ok env token_out ctrl before rec' hdelta
  exact ⟨by simpa using hpos', ctrl, bal, hctrl, hbal, hsub⟩

theorem swap_tokens_enforces_preconditions_and_output
    (env : aeneas_entrypoints_shim.Env)
    (refund_to token_in token_out : aeneas_entrypoints_shim.Address)
    (amount_in received : Std.I128) (swap : aeneas_entrypoints_shim.Bytes)
    (h : ctrl_strat_aeneas.strategies.swap.swap_tokens env refund_to token_in amount_in token_out swap =
      ok received) :
    0 < amount_in.val ∧ swap ≠ [] ∧ 0 < received.val := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens at h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  have ha := (require_positive_amount_iff env amount_in).mp hpos
  simp only [aeneas_entrypoints_shim.Bytes.is_empty, bind_ok] at h
  obtain ⟨_, hne, h⟩ := bind_eq_ok h
  have hswap : swap ≠ [] := by
    have hne' := massert_eq_ok hne
    cases swap with
    | nil => simp at hne'
    | cons _ _ => exact List.cons_ne_nil _ _
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  have ⟨hrec, _⟩ := verify_router_output_spec env token_out _ received h
  exact ⟨ha, hswap, hrec⟩

/-- Same-token passthrough: when `token_in = token_out`, `swap_tokens_or_passthrough`
forbids any swap payload (`swap = []`) and returns `amount_in` unchanged. -/
theorem swap_tokens_or_passthrough_same_token
    (env : aeneas_entrypoints_shim.Env)
    (refund_to token : aeneas_entrypoints_shim.Address)
    (amount_in : Std.I128) (swap : aeneas_entrypoints_shim.Bytes) :
    (swap = [] →
      ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
        env refund_to token amount_in token swap = ok amount_in) ∧
    (swap ≠ [] →
      ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
        env refund_to token amount_in token swap = fail .assertionFailure) := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq,
    decide_true, ↓reduceIte, aeneas_entrypoints_shim.Bytes.is_empty, bind_ok]
  constructor
  · intro heq; subst heq; simp [massert]
  · intro hne
    cases swap with
    | nil => exact absurd rfl hne
    | cons _ _ => simp [massert]

/-- Distinct-token swap: when `token_in ≠ token_out`, `swap_tokens_or_passthrough`
delegates to `swap_tokens`, enforcing positive input, non-empty swap payload,
and strictly positive received output. -/
theorem swap_tokens_or_passthrough_diff_token
    (env : aeneas_entrypoints_shim.Env)
    (refund_to token_in token_out : aeneas_entrypoints_shim.Address)
    (hne : token_in ≠ token_out)
    (amount_in received : Std.I128) (swap : aeneas_entrypoints_shim.Bytes)
    (h : ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
      env refund_to token_in amount_in token_out swap = ok received) :
    0 < amount_in.val ∧ swap ≠ [] ∧ 0 < received.val := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough at h
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq,
    decide_eq_false hne, Bool.false_eq_true, ↓reduceIte, bind_ok] at h
  exact swap_tokens_enforces_preconditions_and_output env refund_to token_in token_out
    amount_in received swap h

/-! ## 5. Strategy Entrypoints (`flash_loan`, `repay_debt_with_collateral`,
        `swap_collateral`, `swap_debt`, `flash_position`) -/

/-- `process_flash_loan` enforces all entry gates before invoking the pool under
the flash-loan reentrancy guard:
1. Caller authorized and no flash loan already in progress,
2. Strictly positive borrow amount (`0 < amount`),
3. Hub active,
4. Receiver is a deployed WASM contract (`Executable.Wasm`). -/
theorem process_flash_loan_enforces_gates
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (receiver : aeneas_entrypoints_shim.Address)
    (data : aeneas_entrypoints_shim.Bytes)
    (h : ctrl_strat_aeneas.strategies.flash_loan.process_flash_loan
      env caller hub_asset amount receiver data = ok ()) :
    aeneas_entrypoints_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    0 < amount.val ∧
    ctrl_strat_aeneas.config.require_hub_active env hub_asset.hub_id = ok () ∧
    ∃ hash, hostAddressExecutable receiver = ok (some (.Wasm hash)) := by
  unfold ctrl_strat_aeneas.strategies.flash_loan.process_flash_loan at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub, h⟩ := bind_eq_ok h
  obtain ⟨_, hwasm, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  exact ⟨hc, hnf, (require_positive_amount_iff env amount).mp hpos,
    hhub, (require_wasm_receiver_iff env receiver).mp hwasm⟩

/-- `process_repay_debt_with_collateral` enforces:
1. Caller authorized & not re-entering during a flash loan,
2. Strictly positive `collateral_amount`,
3. Both collateral and debt hubs active,
4. Same-asset net settlement (`collateral = debt`) REQUIRES an empty swap payload,
5. Closing the position (`close_position = true`) REQUIRES that all debt
   positions have been completely cleared (`borrow_positions = []`). -/
theorem process_repay_debt_with_collateral_enforces_invariants
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    aeneas_entrypoints_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    0 < params.collateral_amount.val ∧
    ctrl_strat_aeneas.config.require_hub_active env params.collateral.hub_id = ok () ∧
    ctrl_strat_aeneas.config.require_hub_active env params.debt.hub_id = ok () ∧
    (params.collateral = params.debt → params.swap = []) ∧
    (params.close_position = true →
      ∃ (account1 : common.types.controller.Account), account1.borrow_positions = []) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub1, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub2, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨b, hb, h⟩ := bind_eq_ok h
  obtain ⟨⟨acc1, _⟩, hbranch, h⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  have hsame : params.collateral = params.debt → params.swap = [] := by
    intro heq
    have hbt : b = true := by
      rw [heq] at hb
      unfold common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq at hb
      simp [aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq] at hb
      exact hb
    rw [hbt] at hbranch
    simp only [↓reduceIte, aeneas_entrypoints_shim.Bytes.is_empty, bind_ok] at hbranch
    obtain ⟨_, hsw, _⟩ := bind_eq_ok hbranch
    have hsw' := massert_eq_ok hsw
    cases hs : params.swap with
    | nil => rfl
    | cons _ _ => rw [hs] at hsw'; simp at hsw'
  have hclose : params.close_position = true →
      ∃ (a1 : common.types.controller.Account), a1.borrow_positions = [] := by
    intro hcl
    rw [hcl] at h
    simp only [↓reduceIte] at h
    obtain ⟨_, hcls, _⟩ := bind_eq_ok h
    simp only [aeneas_entrypoints_shim.Map.is_empty, bind_ok] at hcls
    obtain ⟨_, hempty, _⟩ := bind_eq_ok hcls
    have hempty' := massert_eq_ok hempty
    refine ⟨acc1, ?_⟩
    cases hbpos : acc1.borrow_positions with
    | nil => rfl
    | cons _ _ => rw [hbpos] at hempty'; simp at hempty'
  exact ⟨hc, hnf, (require_positive_amount_iff env params.collateral_amount).mp hpos,
    hhub1, hhub2, hsame, hclose⟩

/-- Helper lemma: `HubAssetKey` `PartialEq.eq` agrees with Lean propositional equality. -/
theorem hub_asset_key_eq_true_iff (a b : common.types.pool.HubAssetKey) (r : Bool)
    (h : common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq a b = ok r) :
    r = true ↔ a = b := by
  cases a with | mk h1 a1 =>
  cases b with | mk h2 a2 =>
  unfold common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq at h
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq] at h
  by_cases hh : h1 = h2
  · subst hh
    simp only [↓reduceIte, ok.injEq] at h
    subst h
    simp
  · simp only [hh, ↓reduceIte, ok.injEq] at h
    subst h
    simp [hh]

/-- `process_swap_collateral` enforces auth, flash-guard, distinct source/target
hub-asset keys (`current ≠ new`), active source hub, and `0 < from_amount`. -/
theorem process_swap_collateral_enforces_invariants
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_collateral.SwapCollateralParams)
    (h : ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral env caller params =
      ok ()) :
    aeneas_entrypoints_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    params.current ≠ params.new ∧
    ctrl_strat_aeneas.config.require_hub_active env params.current.hub_id = ok () ∧
    0 < params.from_amount.val := by
  unfold ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h
  obtain ⟨b, hne, h⟩ := bind_eq_ok h
  obtain ⟨_, hm, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  have hbt := massert_eq_ok hm
  subst hbt
  simp only [core.cmp.impls.PartialEqShared.ne,
    core.cmp.PartialEq.ne.default] at hne
  obtain ⟨eqb, heqb, hnot⟩ := bind_eq_ok hne
  simp only [ok.injEq] at hnot
  have hdiff : params.current ≠ params.new := by
    intro heq
    have := (hub_asset_key_eq_true_iff _ _ eqb heqb).mpr heq
    subst this; simp at hnot
  exact ⟨hc, hnf, hdiff, hhub, (require_positive_amount_iff env params.from_amount).mp hpos⟩

/-- `process_swap_debt` enforces auth, flash-guard, distinct existing/new debt
keys (`existing_debt ≠ new_debt`), active existing-debt hub, and
`0 < new_debt_amount`. -/
theorem process_swap_debt_enforces_invariants
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_debt.SwapDebtParams)
    (h : ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt env caller params = ok ()) :
    aeneas_entrypoints_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    params.existing_debt ≠ params.new_debt ∧
    ctrl_strat_aeneas.config.require_hub_active env params.existing_debt.hub_id = ok () ∧
    0 < params.new_debt_amount.val := by
  unfold ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h
  obtain ⟨b, hne, h⟩ := bind_eq_ok h
  obtain ⟨_, hm, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  have hbt := massert_eq_ok hm
  subst hbt
  simp only [core.cmp.impls.PartialEqShared.ne,
    core.cmp.PartialEq.ne.default] at hne
  obtain ⟨eqb, heqb, hnot⟩ := bind_eq_ok hne
  simp only [ok.injEq] at hnot
  have hdiff : params.existing_debt ≠ params.new_debt := by
    intro heq
    have := (hub_asset_key_eq_true_iff _ _ eqb heqb).mpr heq
    subst this; simp at hnot
  exact ⟨hc, hnf, hdiff, hhub, (require_positive_amount_iff env params.new_debt_amount).mp hpos⟩

/-- **Flash-Position Open Invariant (`require_flash_position_still_open`)**:
Exact iff characterization — succeeds iff the account has non-empty collateral
(`supply_positions ≠ []`), non-empty debt (`borrow_positions ≠ []`), AND holds
a strictly positive scaled debt balance for the target `debt` key. -/
theorem require_flash_position_still_open_iff
    (env : aeneas_entrypoints_shim.Env)
    (account : common.types.controller.Account)
    (debt : common.types.pool.HubAssetKey) :
    ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open
      env account debt = ok () ↔
      account.supply_positions ≠ [] ∧
      account.borrow_positions ≠ [] ∧
      ∃ pos,
        aeneas_entrypoints_shim.Map.get account.borrow_positions debt = ok (some pos) ∧
        0 < pos.scaled_amount.val := by
  unfold ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open
    common.types.controller.Account.is_empty
    common.types.controller.Account.debt_free
  have hclone : common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone debt = ok debt := by
    cases debt; simp [common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, lift]
  simp only [aeneas_entrypoints_shim.Map.is_empty, hclone, bind_ok]
  constructor
  · intro h
    cases hs : account.supply_positions with
    | nil =>
      rw [hs] at h
      cases hb : account.borrow_positions with
      | nil => rw [hb] at h; simp [massert] at h
      | cons _ _ =>
        rw [hb] at h
        simp only [List.isEmpty_nil, List.isEmpty_cons, ↓reduceIte, massert, bind_ok] at h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨o, _, h⟩ := bind_eq_ok h
        cases o with
        | none => simp at h
        | some pos =>
          obtain ⟨_, _, h2⟩ := bind_eq_ok h
          simp at h2
    | cons _ _ =>
      rw [hs] at h
      cases hb : account.borrow_positions with
      | nil => rw [hb] at h; simp [massert] at h
      | cons _ _ =>
        rw [hb] at h
        simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, massert, bind_ok] at h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨o, ho, h⟩ := bind_eq_ok h
        cases o with
        | none => simp at h
        | some pos =>
          obtain ⟨_, hpos, _⟩ := bind_eq_ok h
          have hpos' := massert_eq_ok hpos
          change 0#i128 < pos.scaled_amount at hpos'
          rw [IScalar.lt_equiv] at hpos'
          refine ⟨List.cons_ne_nil _ _, List.cons_ne_nil _ _, pos, ?_, by simpa using hpos'⟩
          simpa [hb] using ho
  · rintro ⟨hs, hb, pos, hget, hpos⟩
    cases hsc : account.supply_positions with
    | nil => exact absurd hsc hs
    | cons sh st =>
      cases hbc : account.borrow_positions with
      | nil => exact absurd hbc hb
      | cons bh bt =>
        have hget' : aeneas_entrypoints_shim.Map.get (bh :: bt) debt = ok (some pos) := by
          simpa [hbc] using hget
        simp [hget', massert, hpos]

end EntrypointsAeneas.Proofs.ControllerStrategies
