/- Formal security proofs against Aeneas-extracted `contracts/swap-aggregator/src/{constants,math,vault,fees,storage}.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge

open Aeneas Aeneas.Std Result
open SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.SwapAggregator

/-! ## 1. Checked Arithmetic, Constants & `scale_amount` Validation -/

theorem checked_add_eq_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b r : Std.I128)
    (h : swap_agg_aeneas.math.checked_add env a b = ok r) : r.val = a.val + b.val := by
  unfold swap_agg_aeneas.math.checked_add at h; simp only [lift, bind_ok] at h
  exact unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.checked_add.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) h

theorem checked_mul_eq_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b r : Std.I128)
    (h : swap_agg_aeneas.math.checked_mul env a b = ok r) : r.val = a.val * b.val := by
  unfold swap_agg_aeneas.math.checked_mul at h; simp only [lift, bind_ok] at h
  exact unwrap_or_else_checked_mul_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.checked_mul.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) h

theorem residual_allowance_ge_floor (credited r : Std.I128)
    (h : swap_agg_aeneas.constants.residual_allowance credited = ok r) :
    1000 ≤ r.val ∧
    (0 ≤ credited.val → r.val = max (credited.val / 1000000) 1000) := by
  unfold swap_agg_aeneas.constants.residual_allowance
    swap_agg_aeneas.constants.RESIDUAL_PPM swap_agg_aeneas.constants.RESIDUAL_DUST_FLOOR at h
  obtain ⟨q, hq, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  rw [i128_max_val]
  exact ⟨le_max_right _ _, fun hnn => by rw [i128_div_eq_ok_of_nonneg_pos hnn (by decide) hq]; rfl⟩

theorem scale_amount_rejects_neg_amount (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding) (hneg : amount.val < 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have hlt : amount < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

theorem scale_amount_rejects_neg_numerator (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hneg : num.val < 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : num < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, h1, h2]

theorem scale_amount_rejects_nonpos_denominator (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : den.val ≤ 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h3 : den ≤ 0#i128 := by rw [IScalar.le_equiv]; simpa using hd
  simp [massert, h1, h2, h3]

theorem scale_amount_ok_implies_valid_operands (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den r : Std.I128) (rnd : common.math.RatioRounding)
    (h : swap_agg_aeneas.math.scale_amount env amount num den rnd = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val := by
  unfold swap_agg_aeneas.math.scale_amount at h
  aeneas_unwrap
  simp only [IScalar.lt_equiv, IScalar.le_equiv] at *
  have : (0#i128 : Std.I128).val = 0 := rfl
  omega

/-! ## 2. Map & Vault Accounting Invariants -/

theorem map_get_set_same {K V : Type _} (m : entrypoints_soroban_sdk_aeneas_shim.Map K V) (k : K) (v : V) :
    entrypoints_soroban_sdk_aeneas_shim.Map.get (mapSetAux k v m) k = ok (some v) := by
  simpa [SdkModels.Map.set] using SdkModels.Map.get_set_same m k v

theorem map_get_set_other {K V : Type _} (m : entrypoints_soroban_sdk_aeneas_shim.Map K V)
    (k k2 : K) (v : V) (hne : k2 ≠ k) :
    entrypoints_soroban_sdk_aeneas_shim.Map.get (mapSetAux k v m) k2 = entrypoints_soroban_sdk_aeneas_shim.Map.get m k2 := by
  simpa [SdkModels.Map.set] using SdkModels.Map.get_set_ne m k k2 v hne

noncomputable def vaultBal (v : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) : Std.I128 :=
  match ((v.balances : List (entrypoints_soroban_sdk_aeneas_shim.Address × Std.I128)).find?
    (fun e => @decide (e.1 = token) (Classical.propDecidable _))).map Prod.snd with
  | some x => x
  | none => 0#i128

noncomputable def vaultCred (v : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) : Std.I128 :=
  match ((v.credited : List (entrypoints_soroban_sdk_aeneas_shim.Address × Std.I128)).find?
    (fun e => @decide (e.1 = token) (Classical.propDecidable _))).map Prod.snd with
  | some x => x
  | none => 0#i128

theorem vault_balance_of_eq (v : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) :
    swap_agg_aeneas.vault.Vault.balance_of v tok = ok (vaultBal v tok) := by
  unfold swap_agg_aeneas.vault.Vault.balance_of vaultBal
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    SdkModels.Map.get, core.option.Option.unwrap_or]
  cases List.find? (fun e => @decide (e.1 = tok) (Classical.propDecidable _)) v.balances <;> rfl

theorem vault_credited_of_eq (v : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) :
    swap_agg_aeneas.vault.Vault.credited_of v tok = ok (vaultCred v tok) := by
  unfold swap_agg_aeneas.vault.Vault.credited_of vaultCred
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    SdkModels.Map.get, core.option.Option.unwrap_or]
  cases List.find? (fun e => @decide (e.1 = tok) (Classical.propDecidable _)) v.credited <;> rfl

private theorem vaultBal_set_same (v : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (val : Std.I128)
    (cred : entrypoints_soroban_sdk_aeneas_shim.Map entrypoints_soroban_sdk_aeneas_shim.Address Std.I128) :
    vaultBal { v with balances := mapSetAux tok val v.balances, credited := cred } tok = val := by
  have hb := vault_balance_of_eq { v with balances := mapSetAux tok val v.balances, credited := cred } tok
  unfold swap_agg_aeneas.vault.Vault.balance_of at hb
  have hm := map_get_set_same v.balances tok val
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hb
  rw [hm] at hb; simpa [core.option.Option.unwrap_or] using hb.symm

private theorem vaultBal_set_other (v : swap_agg_aeneas.vault.Vault)
    (tok t : entrypoints_soroban_sdk_aeneas_shim.Address) (val : Std.I128) (hne : t ≠ tok)
    (cred : entrypoints_soroban_sdk_aeneas_shim.Map entrypoints_soroban_sdk_aeneas_shim.Address Std.I128) :
    vaultBal { v with balances := mapSetAux tok val v.balances, credited := cred } t = vaultBal v t := by
  have hb1 := vault_balance_of_eq { v with balances := mapSetAux tok val v.balances, credited := cred } t
  have hb2 := vault_balance_of_eq v t
  unfold swap_agg_aeneas.vault.Vault.balance_of at hb1 hb2
  have hm := map_get_set_other v.balances tok t val hne
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hb1 hb2
  rw [hm] at hb1; rw [hb1] at hb2; simpa using hb2

private theorem vaultCred_set_same (v : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (val : Std.I128)
    (bal : entrypoints_soroban_sdk_aeneas_shim.Map entrypoints_soroban_sdk_aeneas_shim.Address Std.I128) :
    vaultCred { v with balances := bal, credited := mapSetAux tok val v.credited } tok = val := by
  have hc := vault_credited_of_eq { v with balances := bal, credited := mapSetAux tok val v.credited } tok
  unfold swap_agg_aeneas.vault.Vault.credited_of at hc
  have hm := map_get_set_same v.credited tok val
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hc
  rw [hm] at hc; simpa [core.option.Option.unwrap_or] using hc.symm

private theorem vaultCred_set_other (v : swap_agg_aeneas.vault.Vault)
    (tok t : entrypoints_soroban_sdk_aeneas_shim.Address) (val : Std.I128) (hne : t ≠ tok)
    (bal : entrypoints_soroban_sdk_aeneas_shim.Map entrypoints_soroban_sdk_aeneas_shim.Address Std.I128) :
    vaultCred { v with balances := bal, credited := mapSetAux tok val v.credited } t = vaultCred v t := by
  have hc1 := vault_credited_of_eq { v with balances := bal, credited := mapSetAux tok val v.credited } t
  have hc2 := vault_credited_of_eq v t
  unfold swap_agg_aeneas.vault.Vault.credited_of at hc1 hc2
  have hm := map_get_set_other v.credited tok t val hne
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hc1 hc2
  rw [hm] at hc1; rw [hc1] at hc2; simpa using hc2

theorem vault_withdraw_spec (v v' : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amt : Std.I128)
    (h : swap_agg_aeneas.vault.Vault.withdraw v tok amt = ok v') :
    0 ≤ amt.val ∧
    (0 < amt.val → amt.val ≤ (vaultBal v tok).val) ∧
    (vaultBal v' tok).val = (vaultBal v tok).val - amt.val ∧
    (∀ t, t ≠ tok → vaultBal v' t = vaultBal v t) ∧
    (∀ t, vaultCred v' t = vaultCred v t) := by
  unfold swap_agg_aeneas.vault.Vault.withdraw at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hge0 : 0 ≤ amt.val := by
    rcases (by simpa [Bool.or_eq_true, IScalar.lt_equiv] using massert_eq_ok hnn :
        amt = 0#i128 ∨ 0 ≤ amt.val) with rfl | hge <;> [simp; exact hge]
  by_cases hz : amt = 0#i128
  · subst hz; simp only [↓reduceIte, ok.injEq] at h; subst h
    exact ⟨by omega, fun hpos => by simp at hpos, by simp, fun _ _ => rfl, fun _ => rfl⟩
  · simp only [hz, ↓reduceIte, vault_balance_of_eq,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at h
    obtain ⟨_, hle, h⟩ := bind_eq_ok h
    obtain ⟨diff, hdiff, h⟩ := bind_eq_ok h
    simp only [SdkModels.Map.set, bind_ok, ok.injEq] at h; subst h
    have hbal : amt.val ≤ (vaultBal v tok).val := by
      have hle' := massert_eq_ok hle; rw [IScalar.lt_equiv] at hle'; omega
    exact ⟨hge0, fun _ => hbal, by rw [vaultBal_set_same, i128_sub_eq_ok hdiff],
      fun t hne => vaultBal_set_other v tok t diff hne v.credited, fun _ => rfl⟩

theorem vault_deposit_spec (v v' : swap_agg_aeneas.vault.Vault)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amt : Std.I128)
    (h : swap_agg_aeneas.vault.Vault.deposit v tok amt = ok v') :
    0 ≤ amt.val ∧
    (vaultBal v' tok).val = (vaultBal v tok).val + amt.val ∧
    (vaultCred v' tok).val = (vaultCred v tok).val + amt.val ∧
    (∀ t, t ≠ tok → vaultBal v' t = vaultBal v t) ∧
    (∀ t, t ≠ tok → vaultCred v' t = vaultCred v t) := by
  unfold swap_agg_aeneas.vault.Vault.deposit at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hge0 : 0 ≤ amt.val := by
    rcases (by simpa [Bool.or_eq_true, IScalar.lt_equiv] using massert_eq_ok hnn :
        amt = 0#i128 ∨ 0 ≤ amt.val) with rfl | hge <;> [simp; exact hge]
  by_cases hz : amt = 0#i128
  · subst hz; simp only [↓reduceIte, ok.injEq] at h; subst h
    exact ⟨by omega, by simp, by simp, fun _ _ => rfl, fun _ _ => rfl⟩
  · simp only [hz, ↓reduceIte, vault_balance_of_eq, lift,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, SdkModels.Map.set,
      vault_credited_of_eq, bind_ok] at h
    obtain ⟨newBal, hnewBal, h⟩ := bind_eq_ok h
    have hBalVal := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
      (fun _ hc => by simp [core.option.Option.unwrap_or_else,
        swap_agg_aeneas.vault.Vault.deposit.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) hnewBal
    change (do
      let newCred ← core.option.Option.unwrap_or_else
        swap_agg_aeneas.vault.Vault.deposit.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128
        (I128.checked_add (vaultCred v tok) amt) v.env
      ok { env := v.env, balances := mapSetAux tok newBal v.balances,
           credited := mapSetAux tok newCred v.credited }) = ok v' at h
    obtain ⟨newCred, hnewCred, h⟩ := bind_eq_ok h
    have hCredVal := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
      (fun _ hc => by simp [core.option.Option.unwrap_or_else,
        swap_agg_aeneas.vault.Vault.deposit.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) hnewCred
    cases unwrap_ok_inj h
    exact ⟨hge0, by rw [vaultBal_set_same, hBalVal], by rw [vaultCred_set_same, hCredVal],
      fun t hne => vaultBal_set_other v tok t newBal hne _,
      fun t hne => vaultCred_set_other v tok t newCred hne _⟩

/-! ## 3. Fee Cap, Fee Bounds & Exact Conservation (`fees.rs`) -/

private theorem u32_saturating_add_val (a b : Std.U32) :
    (core.num.U32.saturating_add a b).val = min (2^32 - 1) (a.val + b.val) := by
  simp only [core.num.U32.saturating_add, UScalar.saturating_add, UScalar.val, BitVec.toNat_ofNat,
    UScalar.max_UScalarTy_U32_eq, U32.max, U32.numBits, UScalarTy.numBits]
  exact Nat.mod_eq_of_lt (by omega)

theorem set_static_fee_enforces_cap (env : entrypoints_soroban_sdk_aeneas_shim.Env) (fee_bps : Std.U32) :
    swap_agg_aeneas.fees.set_static_fee env fee_bps = ok () ↔ fee_bps.val ≤ 1000 := by
  unfold swap_agg_aeneas.fees.set_static_fee swap_agg_aeneas.constants.FEE_CAP
    swap_agg_aeneas.storage.set_static_fee_bps
  by_cases h : fee_bps.val ≤ 1000 <;>
    simp [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.instance,
      entrypoints_soroban_sdk_aeneas_shim.storage.Instance.set, massert, UScalar.lt_equiv, h]

theorem checked_protocol_fee_bps_enforces_cap (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (referral_bps : Std.U32) (protocol_bps : Option Std.U32) (resolved : Std.U32)
    (h : swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps protocol_bps = ok resolved) :
    referral_bps.val + resolved.val ≤ 1000 ∧ referral_bps.val ≤ 1000 ∧ resolved.val ≤ 1000 := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP at h
  obtain ⟨p, _, h⟩ := bind_eq_ok h
  simp only [lift, bind_ok] at h
  obtain ⟨_, hcap, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  have hcap' := massert_eq_ok hcap
  change ¬ (1000#u32 < core.num.U32.saturating_add referral_bps resolved) at hcap'
  rw [UScalar.lt_equiv, u32_saturating_add_val] at hcap'
  have : (1000#u32 : Std.U32).val = 1000 := by decide
  omega

theorem fee_amount_eq_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (balance f : Std.I128) (fee_bps : Std.U32) (hbal : 0 ≤ balance.val)
    (h : swap_agg_aeneas.fees.fee_amount env balance fee_bps = ok f) :
    0 ≤ f.val ∧
    f.val = (balance.val * fee_bps.val) / 10000 ∧
    f.val * 10000 ≤ balance.val * fee_bps.val ∧
    (fee_bps.val ≤ 1000 → f.val ≤ balance.val / 10) := by
  unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS at h
  simp only [lift, bind_ok] at h
  obtain ⟨prod, hmul, hdiv⟩ := bind_eq_ok h
  have hprod : prod.val = balance.val * fee_bps.val := by
    rw [checked_mul_eq_ok env balance _ prod hmul, u32_hcast_i128_val]
  have hpnn : 0 ≤ balance.val * (fee_bps.val : Int) := by positivity
  have hqval : f.val = (balance.val * fee_bps.val) / 10000 := by
    rw [i128_div_eq_ok_of_nonneg_pos (by rw [hprod]; exact hpnn) (by decide) hdiv, hprod]; rfl
  refine ⟨by rw [hqval]; omega, hqval, by rw [hqval]; omega, fun hle => ?_⟩
  rw [hqval]; have : balance.val * (fee_bps.val : Int) ≤ balance.val * 1000 := by nlinarith
  omega

theorem fee_amounts_zero_when_no_referral (env : entrypoints_soroban_sdk_aeneas_shim.Env) (amount : Std.I128) :
    swap_agg_aeneas.fees.fee_amounts env amount 0#u64 = ok (0#i128, 0#i128) := by
  unfold swap_agg_aeneas.fees.fee_amounts; simp

theorem fee_amounts_zero_when_nonpos (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64) (hle : amount.val ≤ 0) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (0#i128, 0#i128) := by
  unfold swap_agg_aeneas.fees.fee_amounts
  by_cases hr : referral_id = 0#u64
  · simp [hr]
  · have h' : amount ≤ 0#i128 := by rw [IScalar.le_equiv]; simpa using hle
    simp [hr, h']

theorem fee_amounts_bounds (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount sf rf : Std.I128) (referral_id : Std.U64)
    (h : swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (sf, rf)) :
    0 ≤ sf.val ∧ 0 ≤ rf.val ∧
    (amount.val ≤ 0 → sf.val = 0 ∧ rf.val = 0) ∧
    (0 < amount.val → sf.val + rf.val ≤ amount.val / 10 ∧ sf.val + rf.val ≤ amount.val) := by
  unfold swap_agg_aeneas.fees.fee_amounts at h
  have hzero : sf = 0#i128 → rf = 0#i128 →
      0 ≤ sf.val ∧ 0 ≤ rf.val ∧ (amount.val ≤ 0 → sf.val = 0 ∧ rf.val = 0) ∧
      (0 < amount.val → sf.val + rf.val ≤ amount.val / 10 ∧ sf.val + rf.val ≤ amount.val) := by
    rintro rfl rfl; exact ⟨by simp, by simp, fun _ => ⟨by simp, by simp⟩, fun _ => by simp; omega⟩
  by_cases hr : referral_id = 0#u64
  · simp only [hr, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h; exact hzero h.1.symm h.2.symm
  · simp only [hr, ↓reduceIte] at h
    by_cases hle : amount ≤ 0#i128
    · simp only [hle, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h; exact hzero h.1.symm h.2.symm
    · have hpos : 0 < amount.val := by rw [IScalar.le_equiv] at hle; simp at hle; omega
      simp only [hle, ↓reduceIte] at h
      obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨o1, _, h⟩ := bind_eq_ok h
      cases o1 with
      | none => simp only [ok.injEq, Prod.mk.injEq] at h; exact hzero h.1.symm h.2.symm
      | some cfg =>
        obtain ⟨sbps, hcap, h⟩ := bind_eq_ok h
        obtain ⟨f1, hf1, h⟩ := bind_eq_ok h
        obtain ⟨f2, hf2, hret⟩ := bind_eq_ok h
        obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hret)
        have ⟨hsum, _, _⟩ := checked_protocol_fee_bps_enforces_cap env cfg.fee_bps cfg.protocol_fee_bps sbps hcap
        have ⟨hf1_nn, _, hf1_le, _⟩ := fee_amount_eq_ok env amount f1 sbps (by omega) hf1
        have ⟨hf2_nn, _, hf2_le, _⟩ := fee_amount_eq_ok env amount f2 cfg.fee_bps (by omega) hf2
        have : amount.val * (sbps.val : Int) + amount.val * (cfg.fee_bps.val : Int) ≤ amount.val * 1000 := by
          nlinarith
        exact ⟨hf1_nn, hf2_nn, fun _ => by omega, fun _ => ⟨by omega, by omega⟩⟩

theorem apply_fees_on_token_conserves_balance (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64) (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id = ok ((sf, rf), vault')) :
    0 ≤ sf.val ∧ 0 ≤ rf.val ∧
    sf.val + rf.val ≤ (vaultBal vault token).val ∧
    (vaultBal vault' token).val + sf.val + rf.val = (vaultBal vault token).val ∧
    (∀ t, t ≠ token → vaultBal vault' t = vaultBal vault t) ∧
    (∀ t, vaultCred vault' t = vaultCred vault t) := by
  unfold swap_agg_aeneas.fees.apply_fees_on_token at h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨⟨sf', rf'⟩, hfa, h⟩ := bind_eq_ok h
  obtain ⟨tot, htot, h⟩ := bind_eq_ok h
  have htotVal := checked_add_eq_ok env sf' rf' tot htot
  have ⟨hsf0, hrf0, hnp, hpos⟩ := fee_amounts_bounds env (vaultBal vault token) sf' rf' referral_id hfa
  have hle : sf'.val + rf'.val ≤ (vaultBal vault token).val := by
    by_cases hp : 0 < (vaultBal vault token).val
    · exact (hpos hp).2
    · have := hnp (by omega); omega
  by_cases hnz : tot = 0#i128
  · simp only [hnz, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
    obtain ⟨⟨rfl, rfl⟩, rfl⟩ := h
    have : tot.val = 0 := by rw [hnz]; simp
    exact ⟨hsf0, hrf0, hle, by omega, fun _ _ => rfl, fun _ => rfl⟩
  · simp only [bne_iff_ne.mpr hnz, ↓reduceIte] at h
    obtain ⟨v1, hwd, h⟩ := bind_eq_ok h; obtain ⟨_, _, hret⟩ := bind_eq_ok h
    simp only [ok.injEq, Prod.mk.injEq] at hret; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hret
    have ⟨_, _, hbal', hother, hcred⟩ := vault_withdraw_spec vault v1 token tot hwd
    exact ⟨hsf0, hrf0, hle, by omega, hother, hcred⟩

theorem accrue_fixed_output_fees_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf proto_rev ref_fee : Std.I128)
    (h : swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      ok ((proto_rev, ref_fee), vault')) :
    ref_fee = rf ∧
    sf.val + rf.val ≤ (vaultBal vault token).val - payout.val ∧
    sf.val ≤ proto_rev.val ∧
    payout.val + proto_rev.val + ref_fee.val = (vaultBal vault token).val ∧
    (vaultBal vault' token).val = payout.val ∧
    (∀ t, t ≠ token → vaultBal vault' t = vaultBal vault t) ∧
    (∀ t, vaultCred vault' t = vaultCred vault t) := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees at h
  obtain ⟨cfgFees, hcfg, h⟩ := bind_eq_ok h
  have hcfgVal := checked_add_eq_ok env sf rf cfgFees hcfg
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨rev, hrev, h⟩ := bind_eq_ok h; obtain ⟨_, hslip, h⟩ := bind_eq_ok h
  obtain ⟨prev, hprev, h⟩ := bind_eq_ok h; obtain ⟨v1, hwd, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hret
  have hslip' := massert_eq_ok hslip; rw [IScalar.lt_equiv] at hslip'
  have hrevVal := i128_sub_eq_ok hrev; have hprevVal := i128_sub_eq_ok hprev
  have ⟨_, _, hbal', hother, hcred⟩ := vault_withdraw_spec vault v1 token rev hwd
  exact ⟨rfl, by omega, by omega, by omega, by omega, hother, hcred⟩

/-! ## 4. Fee Bucket Key Bijection, Reserve Safety & Concrete Witnesses -/

theorem bucket_token_inverts_fee_bucket_key (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (b : swap_agg_aeneas.fees.FeeBucket) (tok : entrypoints_soroban_sdk_aeneas_shim.Address) :
    (do let k ← swap_agg_aeneas.fees.FeeBucket.key b tok
        swap_agg_aeneas.storage.bucket_token env k) = ok tok := by
  cases b <;> simp [swap_agg_aeneas.fees.FeeBucket.key, swap_agg_aeneas.storage.bucket_token,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone]

theorem reserve_rejects_negative (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amt : Std.I128) (hneg : amt.val < 0) :
    swap_agg_aeneas.storage.reserve env tok amt = fail .assertionFailure := by
  unfold swap_agg_aeneas.storage.reserve
  have hlt : amt < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

theorem release_rejects_underflow (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amt cur : Std.I128)
    (hcur : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) = ok (some cur))
    (hunder : cur.val < amt.val) :
    swap_agg_aeneas.storage.release env tok amt = fail .assertionFailure := by
  unfold swap_agg_aeneas.storage.release
  have hlt : ¬ (amt.val ≤ cur.val) := by omega
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hcur, core.option.Option.unwrap_or, lift,
    massert, IScalar.lt_equiv, hlt]

theorem fee_amount_nonvacuous :
    swap_agg_aeneas.fees.fee_amount () 100000#i128 25#u32 = ok 250#i128 := by
  unfold swap_agg_aeneas.fees.fee_amount swap_agg_aeneas.math.checked_mul common.constants.shared.BPS
  have hcast : UScalar.hcast .I128 25#u32 = 25#i128 :=
    IScalar.eq_of_val_eq (by rw [u32_hcast_i128_val]; decide)
  simp [hcast, lift, i128_checked_mul_some 100000#i128 25#i128 2500000#i128 (by decide),
    core.option.Option.unwrap_or_else,
    i128_div_ok 2500000#i128 10000#i128 250#i128 (by decide) (by decide) (by decide)]

theorem vault_deposit_withdraw_nonvacuous :
    let v0 : swap_agg_aeneas.vault.Vault := { env := (), balances := [], credited := [] }
    ∃ v1 v2,
      swap_agg_aeneas.vault.Vault.deposit v0 7 1000#i128 = ok v1 ∧
      swap_agg_aeneas.vault.Vault.withdraw v1 7 400#i128 = ok v2 ∧
      vaultBal v2 7 = 600#i128 ∧
      vaultCred v2 7 = 1000#i128 := by
  dsimp
  have hd : swap_agg_aeneas.vault.Vault.deposit { env := (), balances := [], credited := [] } 7 1000#i128 =
      ok { env := (), balances := [(7, 1000#i128)], credited := [(7, 1000#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.deposit
    simp [show (1000#i128 : Std.I128) ≠ 0#i128 by decide, massert, vault_balance_of_eq, vaultBal,
      lift, i128_checked_add_some 0#i128 1000#i128 1000#i128 (by decide),
      core.option.Option.unwrap_or_else, entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
      SdkModels.Map.set, SdkModels.Map.setAux, vault_credited_of_eq, vaultCred]
  have hw : swap_agg_aeneas.vault.Vault.withdraw
      { env := (), balances := [(7, 1000#i128)], credited := [(7, 1000#i128)] } 7 400#i128 =
      ok { env := (), balances := [(7, 600#i128)], credited := [(7, 1000#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.withdraw
    simp [show (400#i128 : Std.I128) ≠ 0#i128 by decide, i128_sub_ok 1000#i128 400#i128 600#i128 (by decide),
      massert, vault_balance_of_eq, vaultBal,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, SdkModels.Map.set, SdkModels.Map.setAux]
  exact ⟨_, _, hd, hw, by simp [vaultBal], by simp [vaultCred]⟩

theorem accrue_fixed_output_fees_nonvacuous
    (hacc : swap_agg_aeneas.storage.accumulate_swap_fees () 7 1#u64 45#i128 5#i128 = ok ()) :
    let v : swap_agg_aeneas.vault.Vault :=
      { env := (), balances := [(7, 1050#i128)], credited := [(7, 1050#i128)] }
    ∃ v',
      swap_agg_aeneas.fees.accrue_fixed_output_fees () v 7 1#u64 1000#i128 (10#i128, 5#i128) =
        ok ((45#i128, 5#i128), v') ∧
      vaultBal v' 7 = 1000#i128 := by
  dsimp
  have hadd : swap_agg_aeneas.math.checked_add () 10#i128 5#i128 = ok 15#i128 := by
    unfold swap_agg_aeneas.math.checked_add
    simp [lift, i128_checked_add_some 10#i128 5#i128 15#i128 (by decide), core.option.Option.unwrap_or_else]
  have hw : swap_agg_aeneas.vault.Vault.withdraw
      { env := (), balances := [(7, 1050#i128)], credited := [(7, 1050#i128)] } 7 50#i128 =
      ok { env := (), balances := [(7, 1000#i128)], credited := [(7, 1050#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.withdraw
    simp [show (50#i128 : Std.I128) ≠ 0#i128 by decide, i128_sub_ok 1050#i128 50#i128 1000#i128 (by decide),
      massert, vault_balance_of_eq, vaultBal,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, SdkModels.Map.set, SdkModels.Map.setAux]
  refine ⟨{ env := (), balances := [(7, 1000#i128)], credited := [(7, 1050#i128)] }, ?_, by simp [vaultBal]⟩
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  simp [hadd, vault_balance_of_eq, vaultBal, i128_sub_ok 1050#i128 1000#i128 50#i128 (by decide),
    massert, i128_sub_ok 50#i128 5#i128 45#i128 (by decide), hw, hacc]

end EntrypointsAeneas.Proofs.SwapAggregator
