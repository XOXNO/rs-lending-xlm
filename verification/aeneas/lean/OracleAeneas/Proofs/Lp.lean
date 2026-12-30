import OracleAeneas.Proofs.Isqrt
import OracleAeneas.Proofs.HalfUp
import OracleAeneas.Proofs.Fp
import SorobanLeanAeneas.Rounding

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open SorobanLeanAeneas.ResultLemmas
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

abbrev OErr := errors.OracleError

/-- `q = ⌊n / d⌋` for a positive divisor: the library's `Rounding.IsFloor`. -/
abbrev IsFloorPos := SorobanLeanAeneas.Rounding.IsFloor

theorem IsFloorPos.unique {n d q₁ q₂ : Int} (hd : 0 < d)
    (h₁ : IsFloorPos n d q₁) (h₂ : IsFloorPos n d q₂) : q₁ = q₂ :=
  SorobanLeanAeneas.Rounding.isFloor_unique hd h₁ h₂

theorem floorPos_of_ediv {n d : Int} (hd : 0 < d) : IsFloorPos n d (n / d) :=
  SorobanLeanAeneas.Rounding.ediv_isFloor n hd

theorem try_u256_to_i128_spec (v : oracle_soroban_sdk_aeneas_shim.U256) :
    oracle.observation.try_u256_to_i128 v ⦃ o =>
      match o with
      | some q => q.val = v.val ∧ v.val < 2^127
      | none => 2^127 ≤ v.val ⦄ := by
  unfold oracle.observation.try_u256_to_i128
  step as ⟨o, ho⟩
  have htm := UScalar.tryMkOpt_eq .U128 v.val; rw [← ho] at htm
  cases o with
  | none =>
    simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual, WP.spec_ok]
    simp only [UScalar.inBounds, UScalarTy.numBits] at htm; omega
  | some w =>
    obtain ⟨hw, _⟩ := htm
    have hmax : (IScalar.hcast .U128 core.num.I128.MAX).val = 2^127 - 1 := by
      simp [core.num.I128.MAX, IScalar.hcast_val_eq, I128.rMax]
    simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok, lift,
      core.bool.Bool.then_some, WP.spec_ok, UScalar.le_equiv, hmax]
    by_cases hle : w.val ≤ 2^127 - 1
    · have hc := UScalar.hcast_inBounds_spec .I128 w (by simp [I128.max, I128.numBits]; omega)
      simp only [lift, WP.spec_ok] at hc
      simp only [hle, decide_true, ↓reduceIte]; exact ⟨by rw [hc, hw], by omega⟩
    · simp only [hle, decide_false, Bool.false_eq_true, ↓reduceIte]; omega

private theorem wad_ok_or_spec {o : Option math.fp.Wad} {Pre : Std.I128 → Prop} {Q : Prop}
    (ho : match o with | some w => Pre w | none => Q) :
    (do
      let o1 ← core.option.Option.map P.Insts.CoreOpsFunctionFnOnceTupleWadI128 o math.fp.Wad.raw
      core.option.Option.ok_or o1 errors.OracleError.InvalidPrice) ⦃ r =>
      match r with
      | .Ok v => Pre v
      | .Err e => e = .InvalidPrice ∧ Q ⦄ := by
  cases o with
  | none => simp only [core.option.Option.map_none, bind_ok, core.option.Option.ok_or, WP.spec_ok]; exact ⟨trivial, ho⟩
  | some w =>
    simp only [core.option.Option.map_some, P.Insts.CoreOpsFunctionFnOnceTupleWadI128,
      P.Insts.CoreOpsFunctionFnOnceTupleWadI128.call_once, math.fp.Wad.raw, bind_tc_ok,
      bind_ok, core.option.Option.ok_or, WP.spec_ok]; exact ho

theorem try_amount_to_wad_spec (amount : Std.I128) (dec : Std.U32) :
    oracle.observation.try_amount_to_wad amount dec ⦃ r =>
      match r with
      | .Ok q => 0 ≤ amount.val ∧ dec.val ≤ 18 ∧ q.val = amount.val * 10^(18 - dec.val)
      | .Err e => e = .InvalidPrice ∧
          (amount.val < 0 ∨ 18 < dec.val ∨ 2^127 ≤ amount.val * 10^(18 - dec.val)) ⦄ := by
  unfold oracle.observation.try_amount_to_wad
  step with Wad_try_from_token_upscale_spec amount dec as ⟨o, ho⟩
  exact wad_ok_or_spec ho

theorem reserve_value_wad_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (leg : oracle.lp.LpLeg) :
    oracle.lp.reserve_value_wad env leg ⦃ r =>
      match r with
      | .Ok v => 0 ≤ leg.reserve.val ∧ 0 ≤ leg.price_wad.val ∧ (10 : Int)^leg.decimals.val < 2^127 ∧
          IsHalfUp (leg.reserve.val * leg.price_wad.val) (10^leg.decimals.val) v.val
      | .Err e => e = .InvalidPrice ∧
          ((2 : Int)^127 ≤ 10^leg.decimals.val ∨ leg.reserve.val < 0 ∨ leg.price_wad.val < 0 ∨
            ∀ q : Int, IsHalfUp (leg.reserve.val * leg.price_wad.val) (10^leg.decimals.val) q →
              2^127 ≤ q) ⦄ := by
  unfold oracle.lp.reserve_value_wad
  simp only [math.fp.Wad.from, core.convert.IntoFrom.into, core.convert.FromSame.from, bind_ok]
  step with Wad_try_value_of_token_spec leg.price_wad env leg.reserve leg.decimals as ⟨o, ho⟩
  exact wad_ok_or_spec ho

abbrev spec_ok_eq := @SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok

theorem isqrt_of_product_eq (env : oracle_soroban_sdk_aeneas_shim.Env) (a b : Std.U128) :
    oracle.lp.isqrt_of_product env a b = ok (Nat.sqrt (a.val * b.val) : oracle_soroban_sdk_aeneas_shim.U256) := by
  obtain ⟨r, hr, h1, h2⟩ := spec_ok_eq (isqrt_of_product_spec env a b)
  rw [hr]; exact congrArg ok (Nat.eq_sqrt.mpr ⟨h1, h2⟩)

theorem isqrt_of_product_comm (env : oracle_soroban_sdk_aeneas_shim.Env) (a b : Std.U128) :
    oracle.lp.isqrt_of_product env a b = oracle.lp.isqrt_of_product env b a := by
  rw [isqrt_of_product_eq, isqrt_of_product_eq, Nat.mul_comm]

theorem reserve_value_wad_cases (env : oracle_soroban_sdk_aeneas_shim.Env) (leg : oracle.lp.LpLeg) :
    (∃ v, oracle.lp.reserve_value_wad env leg = ok (.Ok v)) ∨
      oracle.lp.reserve_value_wad env leg = ok (.Err .InvalidPrice) := by
  obtain ⟨r, hr, hP⟩ := spec_ok_eq (reserve_value_wad_spec env leg)
  rcases r with v | e <;> [exact Or.inl ⟨v, hr⟩; (right; rw [hr, hP.1])]

theorem fair_lp_price_wad_rejects_degenerate (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (h : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨ b.price_wad.val ≤ 0 ∨
      s.total_shares.val ≤ 0) :
    oracle.lp.fair_lp_price_wad env a b s = ok (.Err .InvalidPrice) := by
  unfold oracle.lp.fair_lp_price_wad
  simp only [IScalar.le_equiv, show (0#i128 : Std.I128).val = 0 by simp]
  rcases h with h | h | h | h | h <;> simp [h]

theorem lp_pos_guards {a b : oracle.lp.LpLeg} {s : oracle.lp.LpSupply}
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val) :
    ¬ (a.reserve ≤ 0#i128) ∧ ¬ (b.reserve ≤ 0#i128) ∧ ¬ (a.price_wad ≤ 0#i128) ∧
    ¬ (b.price_wad ≤ 0#i128) ∧ ¬ (s.total_shares ≤ 0#i128) := by
  simp only [IScalar.le_equiv, show (0#i128 : Std.I128).val = 0 by simp]
  exact ⟨by omega, by omega, by omega, by omega, by omega⟩

theorem fair_lp_price_wad_symmetric (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) :
    oracle.lp.fair_lp_price_wad env a b s = oracle.lp.fair_lp_price_wad env b a s := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_lp_price_wad_rejects_degenerate env a b s hdeg,
      fair_lp_price_wad_rejects_degenerate env b a s (by omega)]
  · obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards (a := a) (b := b) (s := s) (by omega)
    unfold oracle.lp.fair_lp_price_wad
    simp only [g1, g2, g3, g4, g5, ↓reduceIte]
    rcases reserve_value_wad_cases env a with ⟨va, ha⟩ | ha <;>
    rcases reserve_value_wad_cases env b with ⟨vb, hb⟩ | hb <;>
      simp only [ha, hb, bind_ok, core.result.Result.Insts.CoreOpsTry.branch, lift]
    rw [isqrt_of_product_comm]

theorem reserve_value_wad_nonneg (env : oracle_soroban_sdk_aeneas_shim.Env) (leg : oracle.lp.LpLeg)
    (v : Std.I128) (h : oracle.lp.reserve_value_wad env leg = ok (.Ok v)) : 0 ≤ v.val := by
  have hs := reserve_value_wad_spec env leg; rw [h, WP.spec_ok] at hs
  exact IsHalfUp.nonneg (by positivity) (Int.mul_nonneg hs.1 hs.2.1) hs.2.2.2

theorem hcast_u128_val (v : Std.I128) (h : 0 ≤ v.val) :
    ((IScalar.hcast .U128 v).val : Int) = v.val := by
  have hb := v.hBounds
  have hc := IScalar.hcast_inBounds_spec .U128 v
    ⟨h, by simp [IScalarTy.numBits, U128.max, U128.numBits] at hb ⊢; omega⟩
  simpa only [lift, WP.spec_ok] using hc

private theorem sqrt_i128_prod_lt (va vb : Std.I128) (hva : 0 ≤ va.val) (hvb : 0 ≤ vb.val) :
    Nat.sqrt ((IScalar.hcast .U128 va).val * (IScalar.hcast .U128 vb).val) < 2^127 := by
  have hvab := i128_bounds va; have hvbb := i128_bounds vb
  have hca := hcast_u128_val va hva; have hcb := hcast_u128_val vb hvb
  set r := Nat.sqrt ((IScalar.hcast .U128 va).val * (IScalar.hcast .U128 vb).val) with hr
  have hr1 : r * r ≤ (IScalar.hcast .U128 va).val * (IScalar.hcast .U128 vb).val := Nat.sqrt_le _
  have hprod : (IScalar.hcast .U128 va).val * (IScalar.hcast .U128 vb).val < 2^127 * 2^127 :=
    Nat.mul_lt_mul'' (by omega) (by omega)
  by_contra hc
  have : 2^127 * 2^127 ≤ r * r := Nat.mul_le_mul (by omega) (by omega)
  omega

theorem u256_div_to_i128_spec (env : oracle_soroban_sdk_aeneas_shim.Env)
    (m : oracle_soroban_sdk_aeneas_shim.U256) (S : Std.I128) (hSpos : 0 < S.val) :
    (do
      let sd ← oracle_soroban_sdk_aeneas_shim.U256.from_u128 env (IScalar.hcast .U128 S)
      let f ← oracle_soroban_sdk_aeneas_shim.U256.div m sd
      let o ← oracle.observation.try_u256_to_i128 f
      core.option.Option.ok_or o errors.OracleError.InvalidPrice) ⦃ r =>
      match r with
      | .Ok p => IsFloorPos (m.val : Int) S.val p.val
      | .Err e => e = .InvalidPrice ∧
          ∀ q : Int, IsFloorPos (m.val : Int) S.val q → 2^127 ≤ q ⦄ := by
  have hcS := hcast_u128_val S (by omega)
  step as ⟨sd, hsd⟩; step as ⟨f, hf⟩
  step with try_u256_to_i128_spec f as ⟨o, ho⟩
  have hsdI : (sd.val : Int) = S.val := by omega
  have hfl := floorPos_of_ediv (n := (m.val : Int)) hSpos
  have hcastq : (f.val : Int) = (m.val : Int) / S.val := by rw [hf, ← hsdI]; push_cast; rfl
  cases o with
  | none =>
    simp only [core.option.Option.ok_or, WP.spec_ok]
    refine ⟨trivial, fun q hq => ?_⟩
    rw [IsFloorPos.unique hSpos hq hfl, ← hcastq]; exact_mod_cast ho
  | some q =>
    simp only [core.option.Option.ok_or, WP.spec_ok]; rw [ho.1, hcastq]; exact hfl

theorem fair_lp_price_wad_value (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (va vb S : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok vb))
    (hS : oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S))
    (hSpos : 0 < S.val) :
    oracle.lp.fair_lp_price_wad env a b s ⦃ r =>
      match r with
      | .Ok p => IsFloorPos (2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10^18) S.val p.val
      | .Err e => e = .InvalidPrice ∧
          ∀ q : Int, IsFloorPos (2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10^18)
            S.val q → 2^127 ≤ q ⦄ := by
  have hva := reserve_value_wad_nonneg env a va ha; have hvb := reserve_value_wad_nonneg env b vb hb
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos
  have g6 : ¬ (S ≤ 0#i128) := by simp only [IScalar.le_equiv, show (0#i128 : Std.I128).val = 0 by simp]; omega
  unfold oracle.lp.fair_lp_price_wad
  simp only [g1, g2, g3, g4, g5, ↓reduceIte, ha, hb, hS, bind_ok,
    core.result.Result.Insts.CoreOpsTry.branch, lift, isqrt_of_product_eq, g6]
  have hca := hcast_u128_val va hva; have hcb := hcast_u128_val vb hvb
  set r := Nat.sqrt ((IScalar.hcast .U128 va).val * (IScalar.hcast .U128 vb).val) with hr
  have hrv : r = Nat.sqrt (va.val.toNat * vb.val.toNat) := by rw [hr]; congr 2 <;> omega
  have hrlt := sqrt_i128_prod_lt va vb hva hvb; rw [← hr] at hrlt
  step as ⟨two, htwo⟩
  step as ⟨tv, htv⟩
  · show r * oracle_soroban_sdk_aeneas_shim.U256.val two ≤ 2^256 - 1; rw [htwo]; omega
  have hrr : oracle_soroban_sdk_aeneas_shim.U256.val r = r := rfl
  have hW : (IScalar.hcast .U128 constants.production.shared.WAD).val = 10^18 := by
    unfold constants.production.shared.WAD; simp [IScalar.hcast_val_eq]
  step as ⟨w, hw⟩; step as ⟨m, hm⟩
  have hdiv := u256_div_to_i128_spec env m S hSpos
  have hcastn : ((m.val : Int)) = 2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10^18 := by
    rw [hm, htv, hrr, htwo, hw, hW, ← hrv]; push_cast; ring
  rwa [hcastn] at hdiv

theorem fair_lp_price_wad_balanced (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (v S : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok v))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok v))
    (hS : oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S))
    (hSpos : 0 < S.val) :
    oracle.lp.fair_lp_price_wad env a b s ⦃ r =>
      match r with
      | .Ok p => IsFloorPos (2 * v.val * 10^18) S.val p.val
      | .Err e => e = .InvalidPrice ∧
          ∀ q : Int, IsFloorPos (2 * v.val * 10^18) S.val q → 2^127 ≤ q ⦄ := by
  have hv := reserve_value_wad_nonneg env a v ha
  have hsq : ((Nat.sqrt (v.val.toNat * v.val.toNat) : Nat) : Int) = v.val := by rw [Nat.sqrt_eq]; omega
  exact WP.spec_mono (fair_lp_price_wad_value env a b s hpos v v S ha hb hS hSpos) (fun r hr => by rwa [hsq] at hr)

theorem try_amount_to_wad_cases (amount : Std.I128) (dec : Std.U32) :
    (∃ v, oracle.observation.try_amount_to_wad amount dec = ok (.Ok v)) ∨
      oracle.observation.try_amount_to_wad amount dec = ok (.Err .InvalidPrice) := by
  obtain ⟨r, hr, hP⟩ := spec_ok_eq (try_amount_to_wad_spec amount dec)
  rcases r with v | e <;> [exact Or.inl ⟨v, hr⟩; (right; rw [hr, hP.1])]

theorem try_amount_to_wad_pos (amount : Std.I128) (dec : Std.U32)
    (S : Std.I128) (hpos : 0 < amount.val)
    (h : oracle.observation.try_amount_to_wad amount dec = ok (.Ok S)) : 0 < S.val := by
  have hs := try_amount_to_wad_spec amount dec; rw [h, WP.spec_ok] at hs; rw [hs.2.2]; positivity

private theorem fair_lp_err_a {env : oracle_soroban_sdk_aeneas_shim.Env} {a b : oracle.lp.LpLeg} {s : oracle.lp.LpSupply}
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Err .InvalidPrice)) :
    oracle.lp.fair_lp_price_wad env a b s = ok (.Err .InvalidPrice) := by
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos; unfold oracle.lp.fair_lp_price_wad
  simp [g1, g2, g3, g4, g5, ha, core.result.Result.Insts.CoreOpsTry.branch,
    core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual, core.convert.FromSame.from]

private theorem fair_lp_err_b {env : oracle_soroban_sdk_aeneas_shim.Env} {a b : oracle.lp.LpLeg} {s : oracle.lp.LpSupply}
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val) {va : Std.I128}
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Err .InvalidPrice)) :
    oracle.lp.fair_lp_price_wad env a b s = ok (.Err .InvalidPrice) := by
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos; unfold oracle.lp.fair_lp_price_wad
  simp [g1, g2, g3, g4, g5, ha, hb, core.result.Result.Insts.CoreOpsTry.branch,
    core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual, core.convert.FromSame.from]

theorem fair_lp_price_wad_share_err (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (va vb : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok vb))
    (hS : oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Err .InvalidPrice)) :
    oracle.lp.fair_lp_price_wad env a b s ⦃ r => r = .Err .InvalidPrice ⦄ := by
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos
  have hrlt := sqrt_i128_prod_lt va vb (reserve_value_wad_nonneg env a va ha) (reserve_value_wad_nonneg env b vb hb)
  unfold oracle.lp.fair_lp_price_wad
  simp only [g1, g2, g3, g4, g5, ↓reduceIte, ha, hb, hS, bind_ok,
    core.result.Result.Insts.CoreOpsTry.branch, lift, isqrt_of_product_eq]
  step as ⟨two, htwo⟩
  step as ⟨tv, htv⟩
  · show Nat.sqrt _ * (two : Nat) ≤ 2^256 - 1; have : (two : Nat) = 2 := htwo; rw [this]; omega
  simp [core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual, core.convert.FromSame.from]

theorem fair_lp_price_wad_rejects_share_decimals (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (hdec : 18 < s.decimals.val) :
    oracle.lp.fair_lp_price_wad env a b s ⦃ r => r = .Err .InvalidPrice ⦄ := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_lp_price_wad_rejects_degenerate env a b s hdeg]; simp
  have hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧
      0 < b.price_wad.val ∧ 0 < s.total_shares.val := by omega
  rcases reserve_value_wad_cases env a with ⟨va, ha⟩ | ha
  · rcases reserve_value_wad_cases env b with ⟨vb, hb⟩ | hb
    · rcases try_amount_to_wad_cases s.total_shares s.decimals with ⟨S, hS⟩ | hS
      · have hs := try_amount_to_wad_spec s.total_shares s.decimals; rw [hS, WP.spec_ok] at hs; omega
      · exact fair_lp_price_wad_share_err env a b s hpos va vb ha hb hS
    · rw [fair_lp_err_b hpos ha hb]; simp
  · rw [fair_lp_err_a hpos ha]; simp

theorem fair_lp_price_wad_fails_closed (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) :
    oracle.lp.fair_lp_price_wad env a b s ⦃ r =>
      match r with
      | .Ok _ => True
      | .Err e => e = .InvalidPrice ⦄ := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_lp_price_wad_rejects_degenerate env a b s hdeg]; simp
  have hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧
      0 < b.price_wad.val ∧ 0 < s.total_shares.val := by omega
  rcases reserve_value_wad_cases env a with ⟨va, ha⟩ | ha
  · rcases reserve_value_wad_cases env b with ⟨vb, hb⟩ | hb
    · rcases try_amount_to_wad_cases s.total_shares s.decimals with ⟨S, hS⟩ | hS
      · apply WP.spec_mono (fair_lp_price_wad_value env a b s hpos va vb S ha hb hS
          (try_amount_to_wad_pos s.total_shares s.decimals S hpos.2.2.2.2 hS))
        rintro (_ | e) hr <;> [trivial; exact hr.1]
      · exact WP.spec_mono (fair_lp_price_wad_share_err env a b s hpos va vb ha hb hS) (fun _ hr => by rw [hr])
    · rw [fair_lp_err_b hpos ha hb]; simp
  · rw [fair_lp_err_a hpos ha]; simp

theorem fair_lp_ok_formula (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (p : Std.I128)
    (h : oracle.lp.fair_lp_price_wad env a b s = ok (.Ok p)) :
    ∃ va vb S : Std.I128, oracle.lp.reserve_value_wad env a = ok (.Ok va) ∧
      oracle.lp.reserve_value_wad env b = ok (.Ok vb) ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      IsFloorPos (2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10^18) S.val p.val := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_lp_price_wad_rejects_degenerate env a b s hdeg] at h; simp at h
  have hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧
      0 < b.price_wad.val ∧ 0 < s.total_shares.val := by omega
  rcases reserve_value_wad_cases env a with ⟨va, ha⟩ | ha
  · rcases reserve_value_wad_cases env b with ⟨vb, hb⟩ | hb
    · rcases try_amount_to_wad_cases s.total_shares s.decimals with ⟨S, hS⟩ | hS
      · have hv := fair_lp_price_wad_value env a b s hpos va vb S ha hb hS
          (try_amount_to_wad_pos s.total_shares s.decimals S hpos.2.2.2.2 hS)
        rw [h, WP.spec_ok] at hv; exact ⟨va, vb, S, ha, hb, hS, hv⟩
      · have he := fair_lp_price_wad_share_err env a b s hpos va vb ha hb hS
        rw [h, WP.spec_ok] at he; simp at he
    · rw [fair_lp_err_b hpos ha hb] at h; simp at h
  · rw [fair_lp_err_a hpos ha] at h; simp at h

end OracleAeneas.Proofs
