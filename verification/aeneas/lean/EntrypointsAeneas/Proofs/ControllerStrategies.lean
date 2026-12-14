/- Formal security proofs against Aeneas-extracted `contracts/controller/src/{payments.rs, strategies/*.rs}`
   and `common/src/validation.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge

open Aeneas Aeneas.Std Result
open SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.ControllerStrategies

/-! ## 1. Common Validation Primitives & Reentrancy/Auth Gates -/

theorem require_positive_amount_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env) (amt : Std.I128) :
    common.validation.require_positive_amount env amt = ok () ↔ 0 < amt.val := by
  unfold common.validation.require_positive_amount
  simp [massert, gt_iff_lt, IScalar.lt_equiv]

theorem require_nonneg_amount_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env) (amt : Std.I128) :
    common.validation.require_nonneg_amount env amt = ok () ↔ 0 ≤ amt.val := by
  unfold common.validation.require_nonneg_amount
  simp [massert, ge_iff_le, IScalar.le_equiv]

theorem require_non_empty_payments_iff {T : Type _} (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (payments : entrypoints_soroban_sdk_aeneas_shim.Vec T) :
    common.validation.require_non_empty_payments env payments = ok () ↔ payments ≠ [] := by
  unfold common.validation.require_non_empty_payments
  cases payments <;> simp [SdkModels.Vec.is_empty, massert]

theorem require_wasm_receiver_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (receiver : entrypoints_soroban_sdk_aeneas_shim.Address) :
    common.validation.require_wasm_receiver env receiver = ok () ↔
      ∃ h, hostAddressExecutable receiver = ok (some (.Wasm h)) := by
  unfold common.validation.require_wasm_receiver
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.executable]
  refine ⟨fun h => ?_, fun ⟨hash, ho⟩ => by simp [ho, massert]⟩
  obtain ⟨o, ho, h⟩ := bind_eq_ok h
  rcases o with _ | ⟨hash | _ | _⟩ <;> simp [massert] at h
  exact ⟨hash, ho⟩

theorem require_not_flash_loaning_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    ctrl_strat_aeneas.risk.validation.require_not_flash_loaning env = ok () ↔
      ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false := by
  unfold ctrl_strat_aeneas.risk.validation.require_not_flash_loaning
  refine ⟨fun h => ?_, fun h => by simp [h, massert]⟩
  aeneas_unwrap at h; simp_all

theorem require_not_flash_loaning_blocks_reentry (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hflash : ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok true) :
    ctrl_strat_aeneas.risk.validation.require_not_flash_loaning env = fail .assertionFailure := by
  simp [ctrl_strat_aeneas.risk.validation.require_not_flash_loaning, hflash, massert]

theorem require_authorized_caller_enforces_gates (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (h : ctrl_strat_aeneas.risk.validation.require_authorized_caller env caller = ok ()) :
    entrypoints_soroban_sdk_aeneas_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false := by
  unfold ctrl_strat_aeneas.risk.validation.require_authorized_caller at h
  obtain ⟨_, hauth, hnf⟩ := bind_eq_ok h
  exact ⟨hauth, (require_not_flash_loaning_iff env).mp hnf⟩

/-! ## 2. Payment Accounting & Router Swap Verification -/

theorem balance_delta_since_eq_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset holder : entrypoints_soroban_sdk_aeneas_shim.Address) (before delta : Std.I128)
    (h : ctrl_strat_aeneas.payments.balance_delta_since env asset holder before = ok delta) :
    ∃ bal, hostTokenBalance asset holder = ok bal ∧ delta.val = bal.val - before.val := by
  unfold ctrl_strat_aeneas.payments.balance_delta_since at h
  simp only [entrypoints_soroban_sdk_aeneas_shim.token.Client.new, entrypoints_soroban_sdk_aeneas_shim.token.Client.balance,
    bind_ok, lift] at h
  obtain ⟨bal, hbal, h⟩ := bind_eq_ok h
  exact ⟨bal, hbal, unwrap_or_else_checked_sub_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      ctrl_strat_aeneas.payments.balance_delta_since.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) h⟩

theorem aggregate_payment_amount_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (prev : Option Std.I128) (amount total : Std.I128)
    (h : ctrl_strat_aeneas.payments.aggregate_payment_amount env prev amount = ok total) :
    0 < amount.val ∧ total.val = (prev.getD 0#i128).val + amount.val := by
  unfold ctrl_strat_aeneas.payments.aggregate_payment_amount at h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  have hbase : core.option.Option.unwrap_or prev 0#i128 = prev.getD 0#i128 := by cases prev <;> rfl
  simp only [lift, bind_ok, hbase] at h
  exact ⟨(require_positive_amount_iff env amount).mp hpos,
    unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
      (fun _ hc => by simp [core.option.Option.unwrap_or_else,
        ctrl_strat_aeneas.payments.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) h⟩

theorem aggregate_positive_payments_rejects_empty (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env [] = fail .assertionFailure := by
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments,
    common.validation.require_non_empty_payments, SdkModels.Vec.is_empty, massert]

theorem verify_router_output_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (token_out : entrypoints_soroban_sdk_aeneas_shim.Address) (before received : Std.I128)
    (h : ctrl_strat_aeneas.strategies.swap.verify_router_output env token_out before = ok received) :
    0 < received.val ∧
    ∃ ctrl bal, hostCurrentContractAddress = ok ctrl ∧
      hostTokenBalance token_out ctrl = ok bal ∧ received.val = bal.val - before.val := by
  unfold ctrl_strat_aeneas.strategies.swap.verify_router_output at h
  simp only [entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h
  obtain ⟨rec', hdelta, h⟩ := bind_eq_ok h
  obtain ⟨_, hpos, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  obtain ⟨bal, hbal, hsub⟩ := balance_delta_since_eq_ok env token_out ctrl before received hdelta
  exact ⟨by simpa [gt_iff_lt, IScalar.lt_equiv] using massert_eq_ok hpos, ctrl, bal, hctrl, hbal, hsub⟩

theorem swap_tokens_rejects_nonpos_amount (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (refund_to token_in token_out : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount_in : Std.I128) (swap : entrypoints_soroban_sdk_aeneas_shim.Bytes) (hle : amount_in.val ≤ 0) :
    ctrl_strat_aeneas.strategies.swap.swap_tokens env refund_to token_in amount_in token_out swap =
      fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens common.validation.require_positive_amount
  have hnot : ¬ (0 < amount_in.val) := by omega
  simp [massert, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem swap_tokens_rejects_empty_swap (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (refund_to token_in token_out : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount_in : Std.I128) (hpos : 0 < amount_in.val) :
    ctrl_strat_aeneas.strategies.swap.swap_tokens env refund_to token_in amount_in token_out [] =
      fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens
  simp [(require_positive_amount_iff env amount_in).mpr hpos, SdkModels.Bytes.is_empty, massert]

theorem swap_tokens_or_passthrough_same_token (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (refund_to token : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount_in : Std.I128) (swap : entrypoints_soroban_sdk_aeneas_shim.Bytes) :
    (swap = [] →
      ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
        env refund_to token amount_in token swap = ok amount_in) ∧
    (swap ≠ [] →
      ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
        env refund_to token amount_in token swap = fail .assertionFailure) := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
  cases swap <;> simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq,
    SdkModels.Bytes.is_empty, massert]

theorem swap_tokens_or_passthrough_diff_token_rejects_nonpos_amount
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (refund_to token_in token_out : entrypoints_soroban_sdk_aeneas_shim.Address)
    (hne : token_in ≠ token_out) (amount_in : Std.I128) (swap : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (hle : amount_in.val ≤ 0) :
    ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
      env refund_to token_in amount_in token_out swap = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq, decide_eq_false hne,
    swap_tokens_rejects_nonpos_amount env refund_to token_in token_out amount_in swap hle]

theorem swap_tokens_or_passthrough_diff_token_rejects_empty_swap
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (refund_to token_in token_out : entrypoints_soroban_sdk_aeneas_shim.Address)
    (hne : token_in ≠ token_out) (amount_in : Std.I128) (hpos : 0 < amount_in.val) :
    ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
      env refund_to token_in amount_in token_out [] = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq, decide_eq_false hne,
    swap_tokens_rejects_empty_swap env refund_to token_in token_out amount_in hpos]

/-! ## 3. Strategy Entrypoints -/

theorem hub_asset_key_eq_true_iff (a b : common.types.pool.HubAssetKey) (r : Bool)
    (h : common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq a b = ok r) :
    r = true ↔ a = b := by
  rcases a with ⟨h1, a1⟩; rcases b with ⟨h2, a2⟩
  unfold common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq at h
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq] at h
  by_cases hh : h1 = h2
  · subst hh; simp only [↓reduceIte, ok.injEq] at h; subst h; simp
  · simp only [hh, ↓reduceIte, ok.injEq] at h; subst h; simp [hh]

private theorem hub_asset_key_ne_true_iff (a b : common.types.pool.HubAssetKey) (r : Bool)
    (h : core.cmp.impls.PartialEqShared.ne
      common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey a b = ok r)
    (hm : massert r = ok ()) : a ≠ b := by
  have hr := massert_eq_ok hm; subst hr
  simp only [core.cmp.impls.PartialEqShared.ne, core.cmp.PartialEq.ne.default] at h
  obtain ⟨eqb, heqb, hnot⟩ := bind_eq_ok h
  intro heq
  have := (hub_asset_key_eq_true_iff _ _ eqb heqb).mpr heq
  subst this; simp at hnot

theorem process_flash_loan_enforces_gates (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address) (hub_asset : common.types.pool.HubAssetKey)
    (amount : Std.I128) (receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (h : ctrl_strat_aeneas.strategies.flash_loan.process_flash_loan
      env caller hub_asset amount receiver data = ok ()) :
    entrypoints_soroban_sdk_aeneas_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    0 < amount.val ∧
    ctrl_strat_aeneas.config.require_hub_active env hub_asset.hub_id = ok () ∧
    ∃ hash, hostAddressExecutable receiver = ok (some (.Wasm hash)) := by
  unfold ctrl_strat_aeneas.strategies.flash_loan.process_flash_loan at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h; obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub, h⟩ := bind_eq_ok h; obtain ⟨_, hwasm, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  exact ⟨hc, hnf, (require_positive_amount_iff env amount).mp hpos,
    hhub, (require_wasm_receiver_iff env receiver).mp hwasm⟩

theorem process_repay_debt_with_collateral_enforces_invariants
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    entrypoints_soroban_sdk_aeneas_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    0 < params.collateral_amount.val ∧
    ctrl_strat_aeneas.config.require_hub_active env params.collateral.hub_id = ok () ∧
    ctrl_strat_aeneas.config.require_hub_active env params.debt.hub_id = ok () ∧
    (params.collateral = params.debt → params.swap = []) ∧
    (params.close_position = true →
      ∃ (account : common.types.controller.Account)
        (cache1 : ctrl_strat_aeneas.context.Context)
        (account1 : common.types.controller.Account)
        (cache2 : ctrl_strat_aeneas.context.Context),
        ctrl_strat_aeneas.storage.get_account env params.account_id = ok account ∧
        ((params.collateral = params.debt ∧
          ∃ settled,
            ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
              env account cache1 params.collateral params.collateral_amount
              ctrl_strat_aeneas.events.PositionAction.RpColNet = ok (settled, account1, cache2)) ∨
         (params.collateral ≠ params.debt ∧
          ctrl_strat_aeneas.strategies.repay_debt_with_collateral.repay_via_collateral_swap
            env caller account cache1 params.collateral params.collateral_amount
            params.debt params.swap = ok (account1, cache2))) ∧
        account1.borrow_positions = []) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h; obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  obtain ⟨_, hhub1, h⟩ := bind_eq_ok h; obtain ⟨_, hhub2, h⟩ := bind_eq_ok h
  obtain ⟨account, hacc, h⟩ := bind_eq_ok h
  iterate 7 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨cache1, _, h⟩ := bind_eq_ok h; obtain ⟨b, hb, h⟩ := bind_eq_ok h
  obtain ⟨⟨acc1, c2⟩, hbranch, h⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  have hbeq := hub_asset_key_eq_true_iff _ _ b hb
  refine ⟨hc, hnf, (require_positive_amount_iff env params.collateral_amount).mp hpos, hhub1, hhub2, ?_, ?_⟩
  · intro heq; rw [hbeq.mpr heq] at hbranch
    simp only [↓reduceIte, SdkModels.Bytes.is_empty, bind_ok] at hbranch
    obtain ⟨_, hsw, _⟩ := bind_eq_ok hbranch
    exact List.isEmpty_iff.mp (massert_eq_ok hsw)
  · intro hcl; rw [hcl] at h; simp only [↓reduceIte] at h
    obtain ⟨_, hcls, _⟩ := bind_eq_ok h
    simp only [SdkModels.Map.is_empty, bind_ok] at hcls
    obtain ⟨_, hempty, _⟩ := bind_eq_ok hcls
    refine ⟨account, cache1, acc1, c2, hacc, ?_, List.isEmpty_iff.mp (massert_eq_ok hempty)⟩
    cases b with
    | true =>
      simp only [↓reduceIte, SdkModels.Bytes.is_empty, bind_ok] at hbranch
      obtain ⟨_, _, hnet⟩ := bind_eq_ok hbranch
      obtain ⟨⟨settled, acc1', c2'⟩, hns, hret⟩ := bind_eq_ok hnet
      have hacc1 := (Prod.mk.inj (unwrap_ok_inj hret)).1; subst hacc1
      cases c2; cases c2'; exact Or.inl ⟨hbeq.mp rfl, settled, hns⟩
    | false =>
      exact Or.inr ⟨fun heq => (by cases hbeq.mpr heq), by simpa using hbranch⟩

theorem process_swap_collateral_enforces_invariants (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_collateral.SwapCollateralParams)
    (h : ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral env caller params = ok ()) :
    entrypoints_soroban_sdk_aeneas_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    params.current ≠ params.new ∧
    ctrl_strat_aeneas.config.require_hub_active env params.current.hub_id = ok () ∧
    0 < params.from_amount.val := by
  unfold ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h; obtain ⟨b, hne, h⟩ := bind_eq_ok h
  obtain ⟨_, hm, h⟩ := bind_eq_ok h; obtain ⟨_, hhub, h⟩ := bind_eq_ok h; obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  exact ⟨hc, hnf, hub_asset_key_ne_true_iff _ _ b hne hm, hhub,
    (require_positive_amount_iff env params.from_amount).mp hpos⟩

theorem process_swap_debt_enforces_invariants (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_debt.SwapDebtParams)
    (h : ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt env caller params = ok ()) :
    entrypoints_soroban_sdk_aeneas_shim.Address.require_auth caller = ok () ∧
    ctrl_strat_aeneas.storage.is_flash_loan_ongoing env = ok false ∧
    params.existing_debt ≠ params.new_debt ∧
    ctrl_strat_aeneas.config.require_hub_active env params.existing_debt.hub_id = ok () ∧
    0 < params.new_debt_amount.val := by
  unfold ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt at h
  obtain ⟨_, hauth, h⟩ := bind_eq_ok h; obtain ⟨b, hne, h⟩ := bind_eq_ok h
  obtain ⟨_, hm, h⟩ := bind_eq_ok h; obtain ⟨_, hhub, h⟩ := bind_eq_ok h; obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  have ⟨hc, hnf⟩ := require_authorized_caller_enforces_gates env caller hauth
  exact ⟨hc, hnf, hub_asset_key_ne_true_iff _ _ b hne hm, hhub,
    (require_positive_amount_iff env params.new_debt_amount).mp hpos⟩

theorem require_flash_position_still_open_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account) (debt : common.types.pool.HubAssetKey) :
    ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open env account debt = ok () ↔
      account.supply_positions ≠ [] ∧
      account.borrow_positions ≠ [] ∧
      ∃ pos, entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions debt = ok (some pos) ∧
        0 < pos.scaled_amount.val := by
  unfold ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open
    common.types.controller.Account.is_empty common.types.controller.Account.debt_free
  have hclone : common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone debt = ok debt := by
    cases debt; simp [common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, lift]
  simp only [SdkModels.Map.is_empty, hclone, bind_ok]
  constructor
  · intro h
    cases hs : account.supply_positions <;> cases hb : account.borrow_positions <;>
      simp only [hs, hb, List.isEmpty_nil, List.isEmpty_cons, Bool.false_eq_true, not_true_eq_false,
        not_false_eq_true, ↓reduceIte, massert, bind_ok] at h
    · simp at h
    · obtain ⟨o, _, h2⟩ := bind_eq_ok h; cases o with
      | none => simp at h2
      | some _ => obtain ⟨_, _, h3⟩ := bind_eq_ok h2; simp at h3
    · simp at h
    · obtain ⟨o, ho, h2⟩ := bind_eq_ok h; cases o with
      | none => simp at h2
      | some pos =>
        obtain ⟨_, hpos, _⟩ := bind_eq_ok h2
        exact ⟨List.cons_ne_nil _ _, List.cons_ne_nil _ _, pos, by simpa [hb] using ho,
          by simpa [gt_iff_lt, IScalar.lt_equiv] using massert_eq_ok hpos⟩
  · rintro ⟨hs, hb, pos, hget, hpos⟩
    cases hsc : account.supply_positions with
    | nil => exact absurd hsc hs
    | cons _ _ =>
      cases hbc : account.borrow_positions with
      | nil => exact absurd hbc hb
      | cons bh bt =>
        have hget' : SdkModels.Map.get (bh :: bt) debt = ok (some pos) := by simpa [hbc] using hget
        simp [hget', massert, gt_iff_lt, IScalar.lt_equiv, hpos]

/-! ## 4. Concrete Non-Vacuity Witnesses -/

theorem swap_tokens_or_passthrough_same_token_nonvacuous :
    ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough () 1 2 500#i128 2 [] = ok 500#i128 ∧
    ctrl_strat_aeneas.strategies.swap.swap_tokens_or_passthrough () 1 2 500#i128 2 [1#u8] =
      fail .assertionFailure :=
  ⟨(swap_tokens_or_passthrough_same_token () 1 2 500#i128 []).1 rfl,
   (swap_tokens_or_passthrough_same_token () 1 2 500#i128 [1#u8]).2 (List.cons_ne_nil _ _)⟩

theorem aggregate_payment_amount_nonvacuous :
    ctrl_strat_aeneas.payments.aggregate_payment_amount () (some 100#i128) 250#i128 = ok 350#i128 := by
  unfold ctrl_strat_aeneas.payments.aggregate_payment_amount
  simp [(require_positive_amount_iff () 250#i128).mpr (by decide), lift, core.option.Option.unwrap_or,
    i128_checked_add_some 100#i128 250#i128 350#i128 (by decide), core.option.Option.unwrap_or_else]

theorem require_flash_position_still_open_nonvacuous :
    let debtKey : common.types.pool.HubAssetKey := { hub_id := 1#u32, asset := 10 }
    let supPos : common.types.pool.AccountPositionRaw :=
      { scaled_amount := 5000#i128, liquidation_threshold := 8000#u32,
        liquidation_bonus := 500#u32, loan_to_value := 7500#u32, liquidation_fees := 100#u32 }
    let debtPos : common.types.pool.DebtPositionRaw := { scaled_amount := 1000#i128 }
    let openAcc : common.types.controller.Account :=
      { owner := 1, spoke_id := 1#u32, mode := .Normal,
        supply_positions := [(debtKey, supPos)], borrow_positions := [(debtKey, debtPos)] }
    let debtFreeAcc : common.types.controller.Account := { openAcc with borrow_positions := [] }
    ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open () openAcc debtKey = ok () ∧
    ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open () debtFreeAcc debtKey =
      fail .assertionFailure := by
  dsimp
  refine ⟨(require_flash_position_still_open_iff () _ _).mpr
    ⟨List.cons_ne_nil _ _, List.cons_ne_nil _ _, ⟨1000#i128⟩, by simp [SdkModels.Map.get], by decide⟩, ?_⟩
  simp [ctrl_strat_aeneas.strategies.flash_position.require_flash_position_still_open,
    common.types.controller.Account.is_empty, common.types.controller.Account.debt_free,
    SdkModels.Map.is_empty, massert]

end EntrypointsAeneas.Proofs.ControllerStrategies
