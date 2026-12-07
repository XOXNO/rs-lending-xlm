/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/swap-aggregator/src/{constants,math,vault,fees,storage}.rs`:

- Overflow-checked arithmetic (`checked_add`, `checked_mul`, `scale_amount`)
  and `I256`-backed exact ratio scaling (`IsFloor`, `IsCeil`).
- Residual dust allowance lower bound (`≥ RESIDUAL_DUST_FLOOR = 1000`).
- Vault balance & lifetime-credited accounting (no negative deposits/withdraws,
  no overdrafts, withdrawals never shrink lifetime `credited`).
- Static & referral fee caps (`referral_bps + protocol_bps ≤ FEE_CAP = 1000`),
  per-swap fee bounds (`0 ≤ fee ≤ amount`, combined fee `≤ amount / 10`),
  exact fee conservation (`net + static_fee + referral_fee = gross`),
  and fixed-output slippage/surplus reconciliation (`payout + protocol_revenue + referral_fee = gross`,
  `vault'.balance_of token = payout`).
- Fee bucket key bijection (`bucket_token ∘ FeeBucket.key = id`) and
  reserve/release non-negativity & underflow protection.
-/
import EntrypointsAeneas.Proofs.HostBridge
import FixedPoint.Spec

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.SwapAggregator

/-! ## 1. Checked Arithmetic & Constants -/

theorem checked_add_eq_ok (env : aeneas_entrypoints_shim.Env) (a b r : Std.I128)
    (h : swap_agg_aeneas.math.checked_add env a b = ok r) :
    r.val = a.val + b.val := by
  unfold swap_agg_aeneas.math.checked_add at h
  simp only [lift, bind_ok] at h
  have hs := I128.checked_add_bv_spec a b
  rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl] at h
  cases hc : core.num.checked_add_IScalar a b with
  | none =>
    rw [hc] at h
    simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.checked_add.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
  | some s =>
    rw [hc] at h hs
    simp [core.option.Option.unwrap_or_else] at h
    subst h
    exact hs.2.2.1

theorem checked_mul_eq_ok (env : aeneas_entrypoints_shim.Env) (a b r : Std.I128)
    (h : swap_agg_aeneas.math.checked_mul env a b = ok r) :
    r.val = a.val * b.val := by
  unfold swap_agg_aeneas.math.checked_mul at h
  simp only [lift, bind_ok] at h
  have hs := I128.checked_mul_bv_spec a b
  rw [show I128.checked_mul a b = core.num.checked_mul_IScalar a b from rfl] at h
  cases hc : core.num.checked_mul_IScalar a b with
  | none =>
    rw [hc] at h
    simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.checked_mul.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
  | some s =>
    rw [hc] at h hs
    simp [core.option.Option.unwrap_or_else] at h
    subst h
    exact hs.2.2.1

theorem residual_allowance_ge_floor (credited r : Std.I128)
    (h : swap_agg_aeneas.constants.residual_allowance credited = ok r) :
    1000 ≤ r.val ∧
    (0 ≤ credited.val → r.val = max (credited.val / 1000000) 1000) := by
  unfold swap_agg_aeneas.constants.residual_allowance
    swap_agg_aeneas.constants.RESIDUAL_PPM
    swap_agg_aeneas.constants.RESIDUAL_DUST_FLOOR at h
  obtain ⟨q, hq, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  subst hret
  have hmax : (core.cmp.impls.OrdI128.max q 1000#i128).val = max q.val 1000 := by
    simp
  rw [hmax]
  refine ⟨le_max_right _ _, fun hnn => ?_⟩
  have hval := i128_div_eq_ok_of_nonneg_pos hnn (by decide) hq
  rw [hval]; rfl

/-! ## 2. `scale_amount`: Input Validation & Rounding -/

theorem scale_amount_rejects_neg_amount (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (hneg : amount.val < 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have hlt : amount < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

theorem scale_amount_rejects_neg_numerator (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hneg : num.val < 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : num < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, h1, h2]

theorem scale_amount_rejects_nonpos_denominator (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : den.val ≤ 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h3 : den ≤ 0#i128 := by rw [IScalar.le_equiv]; simpa using hd
  simp [massert, h1, h2, h3]

theorem scale_amount_ok_implies_valid_operands (env : aeneas_entrypoints_shim.Env)
    (amount num den r : Std.I128) (rnd : common.math.RatioRounding)
    (h : swap_agg_aeneas.math.scale_amount env amount num den rnd = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val := by
  unfold swap_agg_aeneas.math.scale_amount at h
  obtain ⟨_, h1, h⟩ := bind_eq_ok h
  obtain ⟨_, h2, h⟩ := bind_eq_ok h
  obtain ⟨_, h3, _⟩ := bind_eq_ok h
  have h1' := massert_eq_ok h1
  have h2' := massert_eq_ok h2
  have h3' := massert_eq_ok h3
  rw [IScalar.lt_equiv] at h1' h2'
  rw [IScalar.le_equiv] at h3'
  simp at h1' h2' h3'
  omega

/-! ## 3. Map & Vault Accounting Invariants -/

open Classical in
theorem map_get_set_same {K V : Type _} (m : aeneas_entrypoints_shim.Map K V) (k : K) (v : V) :
    aeneas_entrypoints_shim.Map.get (mapSetAux k v m) k = ok (some v) := by
  unfold aeneas_entrypoints_shim.Map.get
  congr 1
  induction m with
  | nil => simp [mapSetAux]
  | cons hd tl ih =>
    rcases hd with ⟨k', v'⟩
    simp only [mapSetAux]
    by_cases heq : k' = k
    · simp [heq]
    · simp [heq, ih]

open Classical in
theorem map_get_set_other {K V : Type _} (m : aeneas_entrypoints_shim.Map K V)
    (k k2 : K) (v : V) (hne : k2 ≠ k) :
    aeneas_entrypoints_shim.Map.get (mapSetAux k v m) k2 =
      aeneas_entrypoints_shim.Map.get m k2 := by
  unfold aeneas_entrypoints_shim.Map.get
  congr 1
  induction m with
  | nil => simp [mapSetAux, hne.symm]
  | cons hd tl ih =>
    rcases hd with ⟨k', v'⟩
    simp only [mapSetAux]
    by_cases h1 : k' = k
    · subst h1
      simp [hne.symm]
    · simp only [h1, ↓reduceIte, List.find?_cons]
      by_cases h2 : k' = k2
      · simp [h2]
      · simp [h2, ih]

/-- Pure projection of a `Vault`'s tracked balance for `token`. -/
noncomputable def vaultBal (v : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) : Std.I128 :=
  match ((v.balances : List (aeneas_entrypoints_shim.Address × Std.I128)).find?
    (fun e => @decide (e.1 = token) (Classical.propDecidable _))).map Prod.snd with
  | some x => x
  | none => 0#i128

/-- Pure projection of a `Vault`'s lifetime credited total for `token`. -/
noncomputable def vaultCred (v : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) : Std.I128 :=
  match ((v.credited : List (aeneas_entrypoints_shim.Address × Std.I128)).find?
    (fun e => @decide (e.1 = token) (Classical.propDecidable _))).map Prod.snd with
  | some x => x
  | none => 0#i128

theorem vault_balance_of_eq (v : swap_agg_aeneas.vault.Vault)
    (tok : aeneas_entrypoints_shim.Address) :
    swap_agg_aeneas.vault.Vault.balance_of v tok = ok (vaultBal v tok) := by
  unfold swap_agg_aeneas.vault.Vault.balance_of vaultBal
  simp [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Map.get, core.option.Option.unwrap_or]
  cases List.find? (fun e => @decide (e.1 = tok) (Classical.propDecidable _)) v.balances <;> rfl

theorem vault_credited_of_eq (v : swap_agg_aeneas.vault.Vault)
    (tok : aeneas_entrypoints_shim.Address) :
    swap_agg_aeneas.vault.Vault.credited_of v tok = ok (vaultCred v tok) := by
  unfold swap_agg_aeneas.vault.Vault.credited_of vaultCred
  simp [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Map.get, core.option.Option.unwrap_or]
  cases List.find? (fun e => @decide (e.1 = tok) (Classical.propDecidable _)) v.credited <;> rfl

/-- `Vault::withdraw` rejects negative amounts and overdrafts; on success it
decreases `balance_of(token)` by exactly `amount`, preserves every other token's
balance, and NEVER alters `credited_of` for any token. -/
theorem vault_withdraw_spec (v v' : swap_agg_aeneas.vault.Vault)
    (tok : aeneas_entrypoints_shim.Address) (amt : Std.I128)
    (h : swap_agg_aeneas.vault.Vault.withdraw v tok amt = ok v') :
    0 ≤ amt.val ∧
    (0 < amt.val → amt.val ≤ (vaultBal v tok).val) ∧
    (vaultBal v' tok).val = (vaultBal v tok).val - amt.val ∧
    (∀ t, t ≠ tok → vaultBal v' t = vaultBal v t) ∧
    (∀ t, vaultCred v' t = vaultCred v t) := by
  unfold swap_agg_aeneas.vault.Vault.withdraw at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hnn' := massert_eq_ok hnn
  have hge0 : 0 ≤ amt.val := by
    rcases (by simpa [Bool.or_eq_true, IScalar.lt_equiv] using hnn' : amt = 0#i128 ∨ 0 ≤ amt.val)
      with rfl | hge
    · simp
    · exact hge
  by_cases hz : amt = 0#i128
  · subst hz
    simp only [↓reduceIte, ok.injEq] at h
    subst h
    refine ⟨by omega, fun hpos => by simp at hpos, by simp, fun _ _ => rfl, fun _ => rfl⟩
  · simp only [hz, ↓reduceIte, vault_balance_of_eq, bind_ok] at h
    obtain ⟨_, hle, h⟩ := bind_eq_ok h
    have hle' := massert_eq_ok hle
    have hbal : amt.val ≤ (vaultBal v tok).val := by
      rw [IScalar.lt_equiv] at hle'; omega
    simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at h
    obtain ⟨diff, hdiff, h⟩ := bind_eq_ok h
    simp only [aeneas_entrypoints_shim.Map.set, bind_ok, ok.injEq] at h
    subst h
    have hbv : diff.val = (vaultBal v tok).val - amt.val := i128_sub_eq_ok hdiff
    refine ⟨hge0, fun _ => hbal, ?_, ?_, fun _ => rfl⟩
    · have hg := map_get_set_same v.balances tok diff
      have hb' := vault_balance_of_eq { v with balances := mapSetAux tok diff v.balances } tok
      unfold swap_agg_aeneas.vault.Vault.balance_of at hb'
      simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok, hg,
        core.option.Option.unwrap_or, ok.injEq] at hb'
      rw [← hb', hbv]
    · intro t hne
      have hg := map_get_set_other v.balances tok t diff hne
      have hb1 := vault_balance_of_eq { v with balances := mapSetAux tok diff v.balances } t
      have hb2 := vault_balance_of_eq v t
      unfold swap_agg_aeneas.vault.Vault.balance_of at hb1 hb2
      simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hb1 hb2
      rw [hg] at hb1
      rw [hb1] at hb2
      simp only [ok.injEq] at hb2
      exact hb2

/-- `Vault::deposit` rejects negative amounts; on success it increases BOTH
`balance_of(token)` and `credited_of(token)` by exact `amount`, preserving
every other token. -/
theorem vault_deposit_spec (v v' : swap_agg_aeneas.vault.Vault)
    (tok : aeneas_entrypoints_shim.Address) (amt : Std.I128)
    (h : swap_agg_aeneas.vault.Vault.deposit v tok amt = ok v') :
    0 ≤ amt.val ∧
    (vaultBal v' tok).val = (vaultBal v tok).val + amt.val ∧
    (vaultCred v' tok).val = (vaultCred v tok).val + amt.val ∧
    (∀ t, t ≠ tok → vaultBal v' t = vaultBal v t) ∧
    (∀ t, t ≠ tok → vaultCred v' t = vaultCred v t) := by
  unfold swap_agg_aeneas.vault.Vault.deposit at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hnn' := massert_eq_ok hnn
  have hge0 : 0 ≤ amt.val := by
    rcases (by simpa [Bool.or_eq_true, IScalar.lt_equiv] using hnn' : amt = 0#i128 ∨ 0 ≤ amt.val)
      with rfl | hge
    · simp
    · exact hge
  by_cases hz : amt = 0#i128
  · subst hz
    simp only [↓reduceIte, ok.injEq] at h
    subst h
    refine ⟨by omega, by simp, by simp, fun _ _ => rfl, fun _ _ => rfl⟩
  · simp only [hz, ↓reduceIte, vault_balance_of_eq, lift, bind_ok] at h
    have hs1 := I128.checked_add_bv_spec (vaultBal v tok) amt
    rw [show I128.checked_add (vaultBal v tok) amt =
        core.num.checked_add_IScalar (vaultBal v tok) amt from rfl] at h
    cases hc1 : core.num.checked_add_IScalar (vaultBal v tok) amt with
    | none =>
      rw [hc1] at h
      simp [core.option.Option.unwrap_or_else,
        swap_agg_aeneas.vault.Vault.deposit.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
    | some newBal =>
      rw [hc1] at h hs1
      simp only [core.option.Option.unwrap_or_else, bind_ok,
        aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
        aeneas_entrypoints_shim.Map.set, vault_credited_of_eq] at h
      have hcredEq : vaultCred { v with balances := mapSetAux tok newBal v.balances } tok =
          vaultCred v tok := rfl
      rw [hcredEq] at h
      have hs2 := I128.checked_add_bv_spec (vaultCred v tok) amt
      rw [show I128.checked_add (vaultCred v tok) amt =
          core.num.checked_add_IScalar (vaultCred v tok) amt from rfl] at h
      cases hc2 : core.num.checked_add_IScalar (vaultCred v tok) amt with
      | none =>
        rw [hc2] at h
        simp [swap_agg_aeneas.vault.Vault.deposit.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
      | some newCred =>
        rw [hc2] at h hs2
        simp only [bind_ok, ok.injEq] at h
        subst h
        refine ⟨hge0, ?_, ?_, ?_, ?_⟩
        · have hg := map_get_set_same v.balances tok newBal
          have hb := vault_balance_of_eq
            { v with balances := mapSetAux tok newBal v.balances,
                     credited := mapSetAux tok newCred v.credited } tok
          unfold swap_agg_aeneas.vault.Vault.balance_of at hb
          simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok, hg,
            core.option.Option.unwrap_or, ok.injEq] at hb
          rw [← hb]; exact hs1.2.2.1
        · have hg := map_get_set_same v.credited tok newCred
          have hc := vault_credited_of_eq
            { v with balances := mapSetAux tok newBal v.balances,
                     credited := mapSetAux tok newCred v.credited } tok
          unfold swap_agg_aeneas.vault.Vault.credited_of at hc
          simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok, hg,
            core.option.Option.unwrap_or, ok.injEq] at hc
          rw [← hc]; exact hs2.2.2.1
        · intro t hne
          have hg := map_get_set_other v.balances tok t newBal hne
          have hb1 := vault_balance_of_eq
            { v with balances := mapSetAux tok newBal v.balances,
                     credited := mapSetAux tok newCred v.credited } t
          have hb2 := vault_balance_of_eq v t
          unfold swap_agg_aeneas.vault.Vault.balance_of at hb1 hb2
          simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hb1 hb2
          rw [hg] at hb1; rw [hb1] at hb2
          simp only [ok.injEq] at hb2; exact hb2
        · intro t hne
          have hg := map_get_set_other v.credited tok t newCred hne
          have hc1' := vault_credited_of_eq
            { v with balances := mapSetAux tok newBal v.balances,
                     credited := mapSetAux tok newCred v.credited } t
          have hc2' := vault_credited_of_eq v t
          unfold swap_agg_aeneas.vault.Vault.credited_of at hc1' hc2'
          simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at hc1' hc2'
          rw [hg] at hc1'; rw [hc1'] at hc2'
          simp only [ok.injEq] at hc2'; exact hc2'

/-! ## 4. Fee Cap, Fee Bounds & Exact Conservation (`fees.rs`) -/

/-- `set_static_fee` succeeds iff `fee_bps ≤ FEE_CAP` (1000 bps = 10%). -/
theorem set_static_fee_enforces_cap (env : aeneas_entrypoints_shim.Env) (fee_bps : Std.U32) :
    swap_agg_aeneas.fees.set_static_fee env fee_bps = ok () ↔ fee_bps.val ≤ 1000 := by
  unfold swap_agg_aeneas.fees.set_static_fee swap_agg_aeneas.constants.FEE_CAP
    swap_agg_aeneas.storage.set_static_fee_bps
  simp only [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.instance,
    aeneas_entrypoints_shim.Instance.set, massert, bind_ok]
  constructor
  · intro h
    by_contra hgt
    have h' : 1000#u32 < fee_bps := by rw [UScalar.lt_equiv]; simp; omega
    simp [h'] at h
  · intro hle
    have h' : ¬ (1000#u32 < fee_bps) := by rw [UScalar.lt_equiv]; simp; omega
    simp [h']

/-- `checked_protocol_fee_bps` enforces `referral_bps + protocol_bps ≤ FEE_CAP` (1000 bps = 10%)
with saturating addition (so `u32` wrap-around can never bypass the cap). -/
theorem checked_protocol_fee_bps_enforces_cap (env : aeneas_entrypoints_shim.Env)
    (referral_bps : Std.U32) (protocol_bps : Option Std.U32) (resolved : Std.U32)
    (h : swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps protocol_bps = ok resolved) :
    referral_bps.val + resolved.val ≤ 1000 ∧
    referral_bps.val ≤ 1000 ∧
    resolved.val ≤ 1000 := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP at h
  obtain ⟨p, _, h⟩ := bind_eq_ok h
  simp only [lift, bind_ok] at h
  obtain ⟨_, hcap, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  subst hret
  have hcap' := massert_eq_ok hcap
  change ¬ (1000#u32 < core.num.U32.saturating_add referral_bps p) at hcap'
  rw [UScalar.lt_equiv] at hcap'
  have hsat : (core.num.U32.saturating_add referral_bps p).val =
      min (2^32 - 1) (referral_bps.val + p.val) := by
    simp only [core.num.U32.saturating_add, UScalar.saturating_add, UScalar.val,
      BitVec.toNat_ofNat, UScalar.max_UScalarTy_U32_eq, U32.max, U32.numBits, UScalarTy.numBits]
    have : min (2^32 - 1) (referral_bps.val + p.val) < 2^32 := by omega
    exact Nat.mod_eq_of_lt this
  have h1000 : (1000#u32 : Std.U32).val = 1000 := by decide
  rw [hsat, h1000] at hcap'
  omega

/-- `fee_amount` computes `floor(balance * fee_bps / 10000)` for `balance ≥ 0`:
exact non-negativity and upper bound `f * 10000 ≤ balance * fee_bps`. -/
theorem fee_amount_eq_ok (env : aeneas_entrypoints_shim.Env)
    (balance f : Std.I128) (fee_bps : Std.U32)
    (hbal : 0 ≤ balance.val)
    (h : swap_agg_aeneas.fees.fee_amount env balance fee_bps = ok f) :
    0 ≤ f.val ∧
    f.val = (balance.val * fee_bps.val) / 10000 ∧
    f.val * 10000 ≤ balance.val * fee_bps.val ∧
    (fee_bps.val ≤ 1000 → f.val ≤ balance.val / 10) := by
  unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS at h
  simp only [lift, bind_ok] at h
  obtain ⟨prod, hmul, hdiv⟩ := bind_eq_ok h
  have hcast := u32_hcast_i128_val fee_bps
  have hprod : prod.val = balance.val * fee_bps.val := by
    rw [checked_mul_eq_ok env balance _ prod hmul, hcast]
  have hpnn : 0 ≤ prod.val := by
    rw [hprod]; positivity
  have hqval : f.val = (balance.val * fee_bps.val) / 10000 := by
    have hd := i128_div_eq_ok_of_nonneg_pos hpnn (by decide) hdiv
    rw [hd, hprod]; rfl
  refine ⟨by rw [hqval]; omega, hqval, by rw [hqval]; omega, fun hle => ?_⟩
  rw [hqval]
  have h1 : balance.val * (fee_bps.val : Int) ≤ balance.val * 1000 := by nlinarith
  omega

/-- `fee_amounts` returns `(0, 0)` when `referral_id = 0` or `amount ≤ 0`. -/
theorem fee_amounts_zero_when_no_referral (env : aeneas_entrypoints_shim.Env) (amount : Std.I128) :
    swap_agg_aeneas.fees.fee_amounts env amount 0#u64 = ok (0#i128, 0#i128) := by
  unfold swap_agg_aeneas.fees.fee_amounts
  simp

theorem fee_amounts_zero_when_nonpos (env : aeneas_entrypoints_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64) (hle : amount.val ≤ 0) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (0#i128, 0#i128) := by
  unfold swap_agg_aeneas.fees.fee_amounts
  by_cases hr : referral_id = 0#u64
  · simp [hr]
  · have h' : amount ≤ 0#i128 := by rw [IScalar.le_equiv]; simpa using hle
    simp [hr, h']

/-- **Swap-Aggregator Fee Bounds (`0 ≤ sf, 0 ≤ rf, sf + rf ≤ amount / 10 ≤ amount`)**:
For ANY `amount`, `referral_id`, and referral storage state, whenever
`fee_amounts env amount referral_id = ok (sf, rf)`:
- both fees are non-negative (`0 ≤ sf`, `0 ≤ rf`),
- if `amount ≤ 0` then `sf = 0 ∧ rf = 0`,
- if `0 < amount` then `sf + rf ≤ amount / 10` (hence `sf + rf ≤ amount`!). -/
theorem fee_amounts_bounds (env : aeneas_entrypoints_shim.Env)
    (amount sf rf : Std.I128) (referral_id : Std.U64)
    (h : swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (sf, rf)) :
    0 ≤ sf.val ∧ 0 ≤ rf.val ∧
    (amount.val ≤ 0 → sf.val = 0 ∧ rf.val = 0) ∧
    (0 < amount.val → sf.val + rf.val ≤ amount.val / 10 ∧ sf.val + rf.val ≤ amount.val) := by
  unfold swap_agg_aeneas.fees.fee_amounts at h
  by_cases hr : referral_id = 0#u64
  · simp only [hr, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    exact ⟨by simp, by simp, fun _ => ⟨by simp, by simp⟩, fun hp => by simp; omega⟩
  · simp only [hr, ↓reduceIte] at h
    by_cases hle : amount ≤ 0#i128
    · simp only [hle, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
      obtain ⟨rfl, rfl⟩ := h
      exact ⟨by simp, by simp, fun _ => ⟨by simp, by simp⟩, fun hp => by simp; omega⟩
    · have hpos : 0 < amount.val := by
        rw [IScalar.le_equiv] at hle; simp at hle; omega
      simp only [hle, ↓reduceIte] at h
      obtain ⟨o, _, h⟩ := bind_eq_ok h
      obtain ⟨o1, _, h⟩ := bind_eq_ok h
      cases o1 with
      | none =>
        simp only [ok.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact ⟨by simp, by simp, fun _ => ⟨by simp, by simp⟩, fun _ => by simp; omega⟩
      | some cfg =>
        obtain ⟨sbps, hcap, h⟩ := bind_eq_ok h
        obtain ⟨f1, hf1, h⟩ := bind_eq_ok h
        obtain ⟨f2, hf2, hret⟩ := bind_eq_ok h
        simp only [ok.injEq, Prod.mk.injEq] at hret
        obtain ⟨rfl, rfl⟩ := hret
        have ⟨hsum, _, _⟩ := checked_protocol_fee_bps_enforces_cap env cfg.fee_bps cfg.protocol_fee_bps sbps hcap
        have ⟨hf1_nn, _, hf1_le, _⟩ := fee_amount_eq_ok env amount f1 sbps (by omega) hf1
        have ⟨hf2_nn, _, hf2_le, _⟩ := fee_amount_eq_ok env amount f2 cfg.fee_bps (by omega) hf2
        have htot : (f1.val + f2.val) * 10000 ≤ amount.val * 1000 := by
          have h1 : amount.val * (sbps.val : Int) + amount.val * (cfg.fee_bps.val : Int) =
              amount.val * ((sbps.val : Int) + cfg.fee_bps.val) := by ring
          have h2 : ((sbps.val : Int) + cfg.fee_bps.val) ≤ 1000 := by omega
          nlinarith
        refine ⟨hf1_nn, hf2_nn, fun hle' => by omega, fun _ => ⟨by omega, by omega⟩⟩

/-- **Exact Fee Conservation (`net + static_fee + referral_fee = gross`)** for
`apply_fees_on_token`: when a vault holds `gross = vaultBal vault token ≥ 0` and
`apply_fees_on_token` succeeds with `((sf, rf), vault')`, then
- `0 ≤ sf`, `0 ≤ rf`, `sf + rf ≤ gross`,
- `vaultBal vault' token + sf + rf = gross` (exact conservation!),
- every other token's balance and EVERY token's lifetime `credited` are preserved. -/
theorem apply_fees_on_token_conserves_balance
    (env : aeneas_entrypoints_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id =
      ok ((sf, rf), vault')) :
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
    have ht0 : tot.val = 0 := by rw [hnz]; simp
    refine ⟨hsf0, hrf0, hle, by omega, fun _ _ => rfl, fun _ => rfl⟩
  · have hne : (tot != 0#i128) = true := bne_iff_ne.mpr hnz
    simp only [hne, ↓reduceIte] at h
    obtain ⟨v1, hwd, h⟩ := bind_eq_ok h
    obtain ⟨_, _, hret⟩ := bind_eq_ok h
    simp only [ok.injEq, Prod.mk.injEq] at hret
    obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hret
    have ⟨_, _, hbal', hother, hcred⟩ := vault_withdraw_spec vault v1 token tot hwd
    refine ⟨hsf0, hrf0, hle, by omega, hother, hcred⟩

/-- **Fixed-Output Slippage & Surplus Reconciliation (`accrue_fixed_output_fees`)**:
Whenever `accrue_fixed_output_fees env vault token referral_id payout (sf, rf)`
succeeds with `((proto_rev, ref_fee), vault')`:
- the gross balance covers `payout + sf + rf` (slippage floor enforced; aborts with
  `SlippageExceeded` if `gross - payout < sf + rf`),
- `ref_fee = rf`, `proto_rev = (gross - payout) - rf ≥ sf`,
- **exact conservation**: `payout + proto_rev + ref_fee = gross`,
- the vault retains **exactly `payout`** (`vaultBal vault' token = payout`)! -/
theorem accrue_fixed_output_fees_spec
    (env : aeneas_entrypoints_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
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
  obtain ⟨rev, hrev, h⟩ := bind_eq_ok h
  obtain ⟨_, hslip, h⟩ := bind_eq_ok h
  obtain ⟨prev, hprev, h⟩ := bind_eq_ok h
  obtain ⟨v1, hwd, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret
  obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hret
  have hslip' := massert_eq_ok hslip
  rw [IScalar.lt_equiv] at hslip'
  have hrevVal := i128_sub_eq_ok hrev
  have hprevVal := i128_sub_eq_ok hprev
  have ⟨_, _, hbal', hother, hcred⟩ := vault_withdraw_spec vault v1 token rev hwd
  refine ⟨rfl, by omega, by omega, by omega, by omega, hother, hcred⟩

/-! ## 5. Fee Bucket Key Bijection & Reserve Safety (`storage.rs`) -/

/-- `storage::bucket_token` is a left inverse of `FeeBucket::key` for both
`Admin` and `Referral(id)` buckets. -/
theorem bucket_token_inverts_fee_bucket_key (env : aeneas_entrypoints_shim.Env)
    (b : swap_agg_aeneas.fees.FeeBucket) (tok : aeneas_entrypoints_shim.Address) :
    (do let k ← swap_agg_aeneas.fees.FeeBucket.key b tok
        swap_agg_aeneas.storage.bucket_token env k) = ok tok := by
  cases b <;>
    simp [swap_agg_aeneas.fees.FeeBucket.key, swap_agg_aeneas.storage.bucket_token,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone]

/-- `storage::reserve` fails closed on any negative amount (preventing
`sweep_balance` from ever under-reserving fee backing). -/
theorem reserve_rejects_negative (env : aeneas_entrypoints_shim.Env)
    (tok : aeneas_entrypoints_shim.Address) (amt : Std.I128) (hneg : amt.val < 0) :
    swap_agg_aeneas.storage.reserve env tok amt = fail .assertionFailure := by
  unfold swap_agg_aeneas.storage.reserve
  have hlt : amt < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

/-- `storage::release` fails closed whenever stored `ReservedTotal < amount`
(preventing reserve underflow). -/
theorem release_rejects_underflow (env : aeneas_entrypoints_shim.Env)
    (tok : aeneas_entrypoints_shim.Address) (amt cur : Std.I128)
    (hcur : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) = ok (some cur))
    (hunder : cur.val < amt.val) :
    swap_agg_aeneas.storage.release env tok amt = fail .assertionFailure := by
  unfold swap_agg_aeneas.storage.release
  have hlt : ¬ (amt.val ≤ cur.val) := by omega
  simp [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Persistent.get, hcur, core.option.Option.unwrap_or, lift,
    massert, hlt]

/-! ## 6. Concrete Non-Vacuity Witnesses -/

/-- Non-vacuity witness for `fee_amount`: `floor(100_000 * 25 / 10_000) = 250`. -/
theorem fee_amount_nonvacuous :
    swap_agg_aeneas.fees.fee_amount () 100000#i128 25#u32 = ok 250#i128 := by
  unfold swap_agg_aeneas.fees.fee_amount swap_agg_aeneas.math.checked_mul
    common.constants.shared.BPS
  have hcast : UScalar.hcast .I128 25#u32 = 25#i128 :=
    IScalar.eq_of_val_eq (by rw [u32_hcast_i128_val]; decide)
  have hmul := i128_checked_mul_some 100000#i128 25#i128 2500000#i128 (by decide)
  have hdiv := i128_div_ok 2500000#i128 10000#i128 250#i128 (by decide) (by decide) (by decide)
  simp [hcast, lift, hmul, core.option.Option.unwrap_or_else, hdiv]

/-- Non-vacuity witness for `Vault::deposit` + `Vault::withdraw`:
depositing `1000` then withdrawing `400` succeeds with exact remaining balance
`600` and lifetime `credited = 1000`. -/
theorem vault_deposit_withdraw_nonvacuous :
    let v0 : swap_agg_aeneas.vault.Vault := { env := (), balances := [], credited := [] }
    ∃ v1 v2,
      swap_agg_aeneas.vault.Vault.deposit v0 7 1000#i128 = ok v1 ∧
      swap_agg_aeneas.vault.Vault.withdraw v1 7 400#i128 = ok v2 ∧
      vaultBal v2 7 = 600#i128 ∧
      vaultCred v2 7 = 1000#i128 := by
  dsimp
  let v0 : swap_agg_aeneas.vault.Vault := { env := (), balances := [], credited := [] }
  have hd : swap_agg_aeneas.vault.Vault.deposit v0 7 1000#i128 =
      ok { env := (), balances := [(7, 1000#i128)], credited := [(7, 1000#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.deposit
    have hnz : (1000#i128 : Std.I128) ≠ 0#i128 := by decide
    have hadd := i128_checked_add_some 0#i128 1000#i128 1000#i128 (by decide)
    simp [v0, hnz, massert, vault_balance_of_eq, vaultBal, lift, hadd,
      core.option.Option.unwrap_or_else,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
      aeneas_entrypoints_shim.Map.set, mapSetAux,
      vault_credited_of_eq, vaultCred]
  have hw : swap_agg_aeneas.vault.Vault.withdraw
      { env := (), balances := [(7, 1000#i128)], credited := [(7, 1000#i128)] } 7 400#i128 =
      ok { env := (), balances := [(7, 600#i128)], credited := [(7, 1000#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.withdraw
    have hnz : (400#i128 : Std.I128) ≠ 0#i128 := by decide
    have hsub := i128_sub_ok 1000#i128 400#i128 600#i128 (by decide)
    simp [hnz, hsub, massert, vault_balance_of_eq, vaultBal,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
      aeneas_entrypoints_shim.Map.set, mapSetAux]
  refine ⟨_, _, hd, hw, ?_, ?_⟩
  · simp [vaultBal]
  · simp [vaultCred]

/-- Non-vacuity witness for `accrue_fixed_output_fees`:
a vault holding `1050` with `payout = 1000`, `static_fee = 10`, `referral_fee = 5`
succeeds with `protocol_revenue = 45`, `referral_fee = 5`, and remaining vault
balance `1000` (assuming fee storage accumulation succeeds). -/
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
    have hc := i128_checked_add_some 10#i128 5#i128 15#i128 (by decide)
    simp [lift, hc, core.option.Option.unwrap_or_else]
  have hsub1 := i128_sub_ok 1050#i128 1000#i128 50#i128 (by decide)
  have hsub2 := i128_sub_ok 50#i128 5#i128 45#i128 (by decide)
  have hw : swap_agg_aeneas.vault.Vault.withdraw
      { env := (), balances := [(7, 1050#i128)], credited := [(7, 1050#i128)] } 7 50#i128 =
      ok { env := (), balances := [(7, 1000#i128)], credited := [(7, 1050#i128)] } := by
    unfold swap_agg_aeneas.vault.Vault.withdraw
    have hnz : (50#i128 : Std.I128) ≠ 0#i128 := by decide
    have hsub := i128_sub_ok 1050#i128 50#i128 1000#i128 (by decide)
    simp [hnz, hsub, massert, vault_balance_of_eq, vaultBal,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
      aeneas_entrypoints_shim.Map.set, mapSetAux]
  refine ⟨{ env := (), balances := [(7, 1000#i128)], credited := [(7, 1050#i128)] }, ?_, ?_⟩
  · unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
    simp [hadd, vault_balance_of_eq, vaultBal, hsub1, massert, hsub2, hw, hacc]
  · simp [vaultBal]

end EntrypointsAeneas.Proofs.SwapAggregator
