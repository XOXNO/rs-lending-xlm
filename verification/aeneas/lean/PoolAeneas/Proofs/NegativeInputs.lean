/-
Universal fail-closed negative, zero, and `i128::MIN` (`core.num.I128.MIN`)
input safety across all extracted pool operations (`supply`, `withdraw`,
`borrow`, `repay`, `net_settle`, `seize`, `recapitalize`, `strategy`, and
`flash` helpers).

Also provides `mul_div_floor_eq_ok` and `from_asset_eq_ok` partial-correctness
lemmas so downstream host proofs (`PoolHost.lean`) can derive fit and ray-range
facts directly from successful Aeneas execution without extra assumptions.
-/
import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

/-! ## Shared partial-correctness lemmas (`mul_div_floor`, `Ray::from_asset`) -/

/-- Whatever `mul_div_floor` returns is the exact floor (partial correctness,
no fit hypothesis): a floor that does not fit `i128` makes it abort. -/
theorem mul_div_floor_eq_ok (env : Env) (x y d q : Std.I128) (hd : d.val ≠ 0)
    (h : math.fp_core.mul_div_floor env x y d = ok q) : IsFloor (x.val * y.val) d.val q.val := by
  have hpb : -2^254 ≤ x.val * y.val ∧ x.val * y.val ≤ 2^254 := by
    have hx := x.hBounds
    have hy := y.hBounds
    simp only [IScalarTy.numBits] at hx hy
    have hax : x.val.natAbs ≤ 2^127 := by omega
    have hay : y.val.natAbs ≤ 2^127 := by omega
    have hp : (x.val * y.val).natAbs ≤ 2^254 := by
      rw [Int.natAbs_mul]
      calc x.val.natAbs * y.val.natAbs ≤ 2^127 * 2^127 := Nat.mul_le_mul hax hay
        _ = 2^254 := by norm_num
    omega
  have hd' : ¬ (d = 0#i128) := fun h0 => hd (by simp [h0])
  have wide : ∀ v, (do
      let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
      let nonneg ← math.fp_core.quotient_is_nonnegative x y d
      let i ← aeneas_pool_shim.I256.mul x256 y256
      let i1 ← math.fp_core.div_floor_i256 env i d256 nonneg
      math.fp_core.to_i128 env i1) = ok v → IsFloor (x.val * y.val) d.val v.val := by
    intro v hv
    unfold math.fp_core.to_i256_operands at hv
    simp only [aeneas_pool_shim.I256.from_i128, bind_ok] at hv
    obtain ⟨nn, hnn_eq, hv⟩ := bind_eq_ok hv
    have hnn := spec_ok_eq (quotient_is_nonnegative_spec x y d hd) hnn_eq
    obtain ⟨i, hi_eq, hv⟩ := bind_eq_ok hv
    have hi : (i : Int) = x.val * y.val := by
      unfold aeneas_pool_shim.I256.mul aeneas_pool_shim.I256.checked at hi_eq
      split at hi_eq
      · simp only [ok.injEq] at hi_eq; exact hi_eq.symm
      · simp at hi_eq
    obtain ⟨f, hf_eq, hv⟩ := bind_eq_ok hv
    have hf := spec_ok_eq (div_floor_i256_spec env i d.val hd (by
        rw [hi]; simp only [aeneas_pool_shim.I256.MIN, aeneas_pool_shim.I256.MAX]; omega)
        nn (by rw [hi]; exact hnn)) hf_eq
    rw [hi] at hf
    unfold math.fp_core.to_i128 at hv
    simp only [aeneas_pool_shim.I256.to_i128, bind_ok] at hv
    have htm := IScalar.tryMkOpt_eq .I128 f
    cases ho : IScalar.tryMkOpt .I128 f with
    | none =>
      rw [ho] at hv
      simp [core.option.Option.unwrap_or_else,
        math.fp_core.to_i128.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hv
    | some w =>
      rw [ho] at hv htm
      simp only [core.option.Option.unwrap_or_else, ok.injEq] at hv
      rw [← hv, htm.1]; exact hf
  unfold math.fp_core.mul_div_floor math.fp_core.require_nonzero_divisor at h
  simp only [massert, hd', not_false_eq_true, ↓reduceIte, bind_ok, lift] at h
  have hmul := I128.checked_mul_bv_spec x y
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl] at h
  cases hc : core.num.checked_mul_IScalar x y with
  | none =>
    rw [hc] at h
    simp only [core.option.Option.and_then, bind_ok] at h
    exact wide q h
  | some m =>
    rw [hc] at hmul h
    obtain ⟨_, _, hm, _⟩ := hmul
    simp only [core.option.Option.and_then,
      math.fp_core.mul_div_floor.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once] at h
    obtain ⟨o1, ho1_eq, h⟩ := bind_eq_ok h
    have ho1 := spec_ok_eq (div_floor_i128_spec m d hd) ho1_eq
    cases o1 with
    | none => exact wide q h
    | some r =>
      simp only [ok.injEq] at h
      rw [← hm, ← h]; exact ho1 r rfl

/-- Partial correctness of `Ray::from_asset` for `dec < 27`: a successful
call guarantees the exact rescaled product `amount * 10^(27 - dec)` fits `i128`. -/
theorem from_asset_eq_ok (env : Env) (amount : Std.I128) (dec : Std.U32) (r : math.fp.Ray)
    (hdec : dec.val < 27) (h : math.fp.Ray.from_asset env amount dec = ok r) :
    r.val = amount.val * 10^(27 - dec.val) ∧
    -2^127 ≤ amount.val * 10^(27 - dec.val) ∧
    amount.val * 10^(27 - dec.val) < 2^127 := by
  have hRD : constants.shared.RAY_DECIMALS = 27#u32 := by
    unfold constants.shared.RAY_DECIMALS; rfl
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up math.fp_core.rescale at h
  rw [hRD] at h
  have hne : ¬ (dec = 27#u32) := fun he => by rw [he] at hdec; simp at hdec
  have hgt : (27#u32 > dec) := by simp only [gt_iff_lt, UScalar.lt_equiv]; simpa using hdec
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff] at h
  have h27 : (27#u32).val = 27 := by simp
  have hle : dec.val ≤ 27 := by omega
  simp only [h27, hle, ↓reduceIte] at h
  obtain ⟨r', hr', hok⟩ := bind_eq_ok h
  simp only [ok.injEq] at hok; subst hok
  have hkEq := UScalar.tryMkOpt_eq .U32 (27 - dec.val)
  simp only [UScalar.tryMk] at hr'
  obtain ⟨k, hk, hr'⟩ := bind_eq_ok hr'
  cases hko : UScalar.tryMkOpt .U32 (27 - dec.val) with
  | none =>
    rw [hko] at hkEq; exfalso; apply hkEq; simp [UScalarTy.numBits]; omega
  | some k0 =>
    rw [hko] at hk hkEq
    simp only [Result.ofOption, ok.injEq] at hk; subst hk
    obtain ⟨hkv, _⟩ := hkEq
    obtain ⟨f, hf, hr'⟩ := bind_eq_ok hr'
    have h10 : (10#i128).val = 10 := by simp
    have hpow : (10 : Int) ^ (27 - dec.val) ≤ 10 ^ 27 :=
      pow_le_pow_right₀ (by norm_num) (by omega)
    have hposPow := pow_pos (show (0 : Int) < 10 by norm_num) (27 - dec.val)
    unfold core.num.I128.checked_pow at hf
    rw [h10] at hf
    generalize hx : (10 : Int) ^ k0.val = x at hf ⊢
    have hxv : x = 10 ^ (27 - dec.val) := by rw [← hx, hkv]
    have hp := IScalar.tryMkOpt_eq .I128 x
    cases hpo : IScalar.tryMkOpt .I128 x with
    | none =>
      rw [hpo] at hp; exfalso; apply hp
      simp only [IScalar.inBounds, IScalarTy.numBits]; rw [hxv]
      have hlt : (10 : Int) ^ 27 < 2 ^ 127 := by norm_num
      norm_num; constructor <;> linarith
    | some f0 =>
      rw [hpo] at hf hp
      simp only [ok.injEq] at hf; subst hf
      obtain ⟨hfv, _⟩ := hp
      rw [hxv] at hfv
      simp only [core.option.Option.and_then,
        math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once] at hr'
      rw [show I128.checked_mul amount f0 = core.num.checked_mul_IScalar amount f0 from rfl] at hr'
      have hmul' := core.num.checked_mul_IScalar_bv_spec amount f0
      cases hmo : core.num.checked_mul_IScalar amount f0 with
      | none =>
        rw [hmo] at hr'
        simp [core.option.Option.unwrap_or_else,
          math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hr'
      | some z =>
        rw [hmo] at hr' hmul'
        obtain ⟨_, _, hzv, _⟩ := hmul'
        simp only [core.option.Option.unwrap_or_else, bind_ok, ok.injEq] at hr'
        rw [← hr', hzv, hfv]
        have hzb := z.hBounds
        simp only [IScalarTy.numBits] at hzb
        refine ⟨rfl, ?_, ?_⟩ <;> rw [← hfv, ← hzv] <;> omega

/-- Partial correctness of `ops.supply.apply`: derives `hA` and `hfit` from `ok r`. -/
theorem supply_fit_of_ok (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (h : ops.supply.apply env entry = ok r) :
    entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127 ∧
    ∃ q : Int, IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
      c.supply_index.val q ∧ q < 2^127 := by
  unfold ops.supply.apply at h
  obtain ⟨_, _, h⟩ := load_bind_ok hsync h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨m, hm, _⟩ := bind_eq_ok h
  unfold market_cache.scale.Cache.calculate_scaled_supply
    rates.scaling.calculate_scaled_supply math.fp.Ray.div_floor at hm
  obtain ⟨r0, hr0, hm⟩ := bind_eq_ok hm
  obtain ⟨m0, hm0, hmEq⟩ := bind_eq_ok hm
  simp only [ok.injEq] at hmEq; subst hmEq
  obtain ⟨hr0v, _, hr0hi⟩ := from_asset_eq_ok c.env entry.action.amount c.params.asset_decimals r0
    (by omega) hr0
  have hfl := mul_div_floor_eq_ok c.env r0 constants.shared.RAY c.supply_index m0
    (by have := hinv.si_pos; omega) hm0
  rw [hr0v, ray_val] at hfl
  have hmb := m0.hBounds; simp only [IScalarTy.numBits] at hmb
  exact ⟨hr0hi, m0.val, hfl, by omega⟩

/-- Partial correctness of `ops.borrow.mint_debt`: derives `hA` from `ok (c1, p1)`. -/
theorem mint_debt_fit_of_ok (env : Env) (c : market_cache.Cache) (pos amount : Std.I128)
    (hdec : c.params.asset_decimals.val ≤ 18)
    (c1 : market_cache.Cache) (p1 : math.fp.Ray)
    (h : ops.borrow.mint_debt env c pos amount = ok (c1, p1)) :
    amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127 := by
  unfold ops.borrow.mint_debt at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨m, hm, _⟩ := bind_eq_ok h
  unfold market_cache.scale.Cache.calculate_scaled_borrow
    rates.scaling.calculate_scaled_borrow math.fp.Ray.div_ceil at hm
  obtain ⟨r0, hr0, _⟩ := bind_eq_ok hm
  exact (from_asset_eq_ok c.env amount c.params.asset_decimals r0 (by omega) hr0).2.2

/-- Partial correctness of `ops.borrow.accounting`: derives `hA` from `ok r`. -/
theorem borrow_fit_of_ok (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127 := by
  unfold ops.borrow.accounting at h
  obtain ⟨_, _, h⟩ := load_bind_ok hsync h
  obtain ⟨⟨c1, p1⟩, hmd, _⟩ := bind_eq_ok h
  exact mint_debt_fit_of_ok env c _ entry.action.amount hdec c1 p1 hmd

/-- Partial correctness of `ops.strategy.accounting`: derives `hA` from `ok r`. -/
theorem strategy_fit_of_ok (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hdec : c.params.asset_decimals.val ≤ 18)
    (r : ops.strategy.StrategyOutcome) (h : ops.strategy.accounting env action charge = ok r) :
    action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127 := by
  unfold ops.strategy.accounting at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  have h := renew_bind_ok hsync h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  rw [ray_from_same, bind_ok] at h
  obtain ⟨⟨c1, p1⟩, hmd, _⟩ := bind_eq_ok h
  exact mint_debt_fit_of_ok env c _ action.amount hdec c1 p1 hmd

/-- Partial correctness of `ops.net_settle.apply`: derives both `hfitS` and `hfitD`
directly from `ok r` without requiring `position ≤ market_total`. -/
theorem net_settle_fit_of_ok (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.hub_asset = ok c)
    (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (h : ops.net_settle.apply env entry = ok r) :
    (∃ q : Int, IsFloor (entry.supply_position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127) ∧
    (∃ q : Int, IsCeil (entry.debt_position.scaled_amount.val * c.borrow_index.val)
      (10^27) q ∧ q < 2^127) := by
  unfold ops.net_settle.apply at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  have h := sync_bind_ok hsync h
  rw [ray_from_same, bind_ok, ray_from_same, bind_ok] at h
  obtain ⟨⟨_, _, _⟩, hrn, _⟩ := bind_eq_ok h
  unfold market_cache.scale.Cache.resolve_net_settle rates.scaling.resolve_net_settle at hrn
  obtain ⟨sf, hsf, hrn⟩ := bind_eq_ok hrn
  obtain ⟨dc, hdc, _⟩ := bind_eq_ok hrn
  unfold rates.scaling.unscale_supply_floor math.fp.Ray.mul_floor at hsf
  obtain ⟨qs, hqs, _⟩ := bind_eq_ok hsf
  obtain ⟨qs0, hqs0, hqsEq⟩ := bind_eq_ok hqs
  simp only [ok.injEq] at hqsEq; subst hqsEq
  have hfl := mul_div_floor_eq_ok c.env entry.supply_position.scaled_amount c.supply_index
    constants.shared.RAY qs0 (by rw [ray_val]; norm_num) hqs0
  rw [ray_val] at hfl
  have hqsb := qs0.hBounds; simp only [IScalarTy.numBits] at hqsb
  unfold rates.scaling.unscale_borrow_ceil math.fp.Ray.mul_ceil at hdc
  obtain ⟨d0, hd0, _⟩ := bind_eq_ok hdc
  obtain ⟨qd, hqd, hqdEq⟩ := bind_eq_ok hd0
  simp only [ok.injEq] at hqdEq; subst hqdEq
  have hcl := mul_div_ceil_eq_ok c.env entry.debt_position.scaled_amount c.borrow_index
    constants.shared.RAY qd (by rw [ray_val]; norm_num) hqd
  rw [ray_val] at hcl
  have hqdb := i128_bounds qd
  exact ⟨⟨qs0.val, hfl, by omega⟩, ⟨qd.val, hcl, by omega⟩⟩

/-! ## Validation fail-closed primitives -/

/-- `validation::require_nonneg_amount` rejects every negative `i128` (`< 0`). -/
theorem require_nonneg_amount_fail_neg (env : Env) {a : Std.I128} (hneg : a.val < 0) :
    validation.require_nonneg_amount env a = .fail .assertionFailure := by
  unfold validation.require_nonneg_amount
  have h : ¬ (a >= 0#i128) := by simp [IScalar.le_equiv]; omega
  simp [massert, h]

/-- `validation::require_nonneg_amount` rejects `i128::MIN` (`core.num.I128.MIN`). -/
theorem require_nonneg_amount_fail_min (env : Env) :
    validation.require_nonneg_amount env core.num.I128.MIN = .fail .assertionFailure :=
  require_nonneg_amount_fail_neg env (by rw [i128_min_val]; norm_num)

/-- `validation::require_positive_amount` rejects every non-positive `i128` (`≤ 0`). -/
theorem require_positive_amount_fail_nonpos (env : Env) {a : Std.I128} (hle : a.val ≤ 0) :
    validation.require_positive_amount env a = .fail .assertionFailure := by
  unfold validation.require_positive_amount
  have h : ¬ (a > 0#i128) := by simp [IScalar.lt_equiv]; omega
  simp [massert, h]

/-- `validation::require_positive_amount` rejects `0`. -/
theorem require_positive_amount_fail_zero (env : Env) :
    validation.require_positive_amount env 0#i128 = .fail .assertionFailure :=
  require_positive_amount_fail_nonpos env (by decide)

/-- `validation::require_positive_amount` rejects `i128::MIN` (`core.num.I128.MIN`). -/
theorem require_positive_amount_fail_min (env : Env) :
    validation.require_positive_amount env core.num.I128.MIN = .fail .assertionFailure :=
  require_positive_amount_fail_nonpos env (by rw [i128_min_val]; norm_num)

/-- `ops::load_leg` fails closed with `.assertionFailure` whenever `amount < 0`
or `position.scaled_amount < 0` (covering `i128::MIN` on both fields). -/
theorem load_leg_fail_neg (env : Env) (action : types.pool.PoolAction)
    (hbad : action.amount.val < 0 ∨ action.position.scaled_amount.val < 0) :
    ops.load_leg env action = .fail .assertionFailure := by
  unfold ops.load_leg
  by_cases ha : action.amount.val < 0
  · simp [require_nonneg_amount_fail_neg env ha]
  · have hs : action.position.scaled_amount.val < 0 := by omega
    have hok : validation.require_nonneg_amount env action.amount = ok () := by
      unfold validation.require_nonneg_amount
      have hge : action.amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
      simp [massert, hge]
    simp [hok, require_nonneg_amount_fail_neg env hs]

/-! ## Per-operation fail-closed negative / zero / `i128::MIN` theorems -/

/-- **`supply` fail-closed on negative / `i128::MIN` amount or negative `scaled_amount`.** -/
theorem supply_fail_neg (env : Env) (entry : types.pool.PoolSupplyEntry)
    (hbad : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) :
    ops.supply.apply env entry = .fail .assertionFailure := by
  unfold ops.supply.apply
  simp [load_leg_fail_neg env entry.action hbad]

theorem supply_fail_min_amount (env : Env) (entry : types.pool.PoolSupplyEntry)
    (hmin : entry.action.amount = core.num.I128.MIN) :
    ops.supply.apply env entry = .fail .assertionFailure :=
  supply_fail_neg env entry (.inl (by rw [hmin, i128_min_val]; norm_num))

/-- **`withdraw` fail-closed on negative `protocol_fee`, negative / `i128::MIN` `amount`,
or negative `scaled_amount`.** -/
theorem withdraw_fail_neg (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (hbad : entry.protocol_fee.val < 0 ∨ entry.action.amount.val < 0 ∨
      entry.action.position.scaled_amount.val < 0) :
    ops.withdraw.accounting env isl entry = .fail .assertionFailure := by
  unfold ops.withdraw.accounting
  by_cases hf : entry.protocol_fee.val < 0
  · simp [require_nonneg_amount_fail_neg env hf]
  · have hok : validation.require_nonneg_amount env entry.protocol_fee = ok () := by
      unfold validation.require_nonneg_amount
      have hge : entry.protocol_fee >= 0#i128 := by simp [IScalar.le_equiv]; omega
      simp [massert, hge]
    have hleg : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 := by omega
    simp [hok, load_leg_fail_neg env entry.action hleg]

theorem withdraw_fail_min_amount (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (hmin : entry.action.amount = core.num.I128.MIN) :
    ops.withdraw.accounting env isl entry = .fail .assertionFailure :=
  withdraw_fail_neg env isl entry (.inr (.inl (by rw [hmin, i128_min_val]; norm_num)))

/-- `withhold_liquidation_fee` reduces `revenue` if called directly with `fee < 0`
(demonstrating why `ops.withdraw.accounting` enforces `require_nonneg_amount` upfront). -/
theorem withhold_liquidation_fee_neg_reduces_revenue (env : Env) (c : market_cache.Cache)
    (gross fee : Std.I128) (hfee : fee.val < 0)
    (hsi : 0 < c.supply_index.val) (hdec : c.params.asset_decimals.val < 27)
    (r : Std.I128 × market_cache.Cache)
    (h : ops.withdraw.withhold_liquidation_fee env c gross true fee = ok r) :
    r.2.revenue.val < c.revenue.val := by
  unfold ops.withdraw.withhold_liquidation_fee at h
  have hf0 : ¬ (fee = 0#i128) := fun he => by rw [he] at hfee; simp at hfee
  simp only [↓reduceIte, hf0] at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨mp, hmp, h⟩ := bind_eq_ok h
  simp only [market_cache.Cache.impl.params, ok.injEq] at hmp; subst hmp
  obtain ⟨fr, hfr, h⟩ := bind_eq_ok h
  have hfrv := (from_asset_eq_ok env fee c.params.asset_decimals fr hdec hfr).1
  obtain ⟨c1, hc1, h⟩ := bind_eq_ok h
  obtain ⟨o, ho, h⟩ := bind_eq_ok h
  obtain ⟨g1, hg1, hRet⟩ := bind_eq_ok h
  simp only [ok.injEq] at hRet; obtain ⟨_, rfl⟩ := hRet
  have hfrNeg : fr.val < 0 := by
    have hp := pow_pos (show (0 : Int) < 10 by norm_num) (27 - c.params.asset_decimals.val)
    rw [hfrv]; exact Int.mul_neg_of_neg_of_pos hfee hp
  unfold interest.add_protocol_revenue at hc1
  have hne0 : (math.fp.Ray.Insts.CoreCmpPartialEqRay.eq fr math.fp.Ray.ZERO) = ok false := by
    simp [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, math.fp.Ray.ZERO]
    intro heq; omega
  rw [hne0] at hc1
  simp only [Bool.false_eq_true, ↓reduceIte, bind_ok] at hc1
  obtain ⟨_, _, hc1⟩ := bind_eq_ok hc1
  obtain ⟨si', hsi', hc1⟩ := bind_eq_ok hc1
  simp only [market_cache.Cache.impl.supply_index, ok.injEq] at hsi'; subst hsi'
  obtain ⟨sup0, hsup0, hc1⟩ := bind_eq_ok hc1
  simp only [market_cache.Cache.impl.supplied, ok.injEq] at hsup0; subst hsup0
  obtain ⟨fs, hfs, hc1⟩ := bind_eq_ok hc1
  unfold market_cache.shares.Cache.accrue_revenue at hc1
  obtain ⟨rev', hrev', hc1⟩ := bind_eq_ok hc1
  obtain ⟨sup', hsup', hc1⟩ := bind_eq_ok hc1
  simp only [ok.injEq] at hc1; subst hc1
  have hrevVal := ray_checked_add_eq_ok c.env c.revenue fs rev' hrev'
  unfold rates.index.protocol_fee_shares at hfs
  obtain ⟨raw, hraw, hfs⟩ := bind_eq_ok hfs
  have hrawSpec := spec_ok_eq (ray_div_floor_saturating_spec c.env fr c.supply_index (by omega)) hraw
  obtain ⟨q, hq⟩ := exists_isFloor (fr.val * 10^27) c.supply_index.val (by omega)
  have hqNeg : q < 0 := by
    unfold IsFloor at hq; rw [ite_eq_left hsi] at hq
    have : fr.val * 10^27 < 0 := by nlinarith
    nlinarith
  have hrawNeg : raw.val < 0 := by rw [hrawSpec q hq]; omega
  simp only [math.fp.Ray.raw, lift, bind_ok] at hfs
  rw [ray_from_same] at hfs
  simp only [ok.injEq] at hfs; subst hfs
  rw [min_i128_val] at hrevVal
  dsimp only; omega

/-- **`borrow` fail-closed on negative / `i128::MIN` amount or negative `scaled_amount`.** -/
theorem borrow_fail_neg (env : Env) (entry : types.pool.PoolBorrowEntry)
    (hbad : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) :
    ops.borrow.accounting env entry = .fail .assertionFailure := by
  unfold ops.borrow.accounting
  simp [load_leg_fail_neg env entry.action hbad]

theorem borrow_fail_min_amount (env : Env) (entry : types.pool.PoolBorrowEntry)
    (hmin : entry.action.amount = core.num.I128.MIN) :
    ops.borrow.accounting env entry = .fail .assertionFailure :=
  borrow_fail_neg env entry (.inl (by rw [hmin, i128_min_val]; norm_num))

/-- `ops.borrow.mint_debt` fails closed with `.assertionFailure` on any `amount ≤ 0`. -/
theorem mint_debt_fail_nonpos (env : Env) (c : market_cache.Cache)
    (pos : math.fp.Ray) (amount : Std.I128) (hle : amount.val ≤ 0) :
    ops.borrow.mint_debt env c pos amount = .fail .assertionFailure := by
  unfold ops.borrow.mint_debt
  simp [require_positive_amount_fail_nonpos env hle]

/-- **`borrow` fails closed on `amount = 0` (and any `amount ≤ 0`)**: never returns `ok`,
and returns `.fail .assertionFailure` whenever `ops.synced_market` succeeds. -/
theorem borrow_fail_nonpos_no_ok (env : Env) (entry : types.pool.PoolBorrowEntry)
    (hle : entry.action.amount.val ≤ 0) (r : ops.borrow.BorrowOutcome)
    (h : ops.borrow.accounting env entry = ok r) : False := by
  unfold ops.borrow.accounting at h
  obtain ⟨⟨c, p⟩, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨c1, p1⟩, hmd, _⟩ := bind_eq_ok h
  rw [mint_debt_fail_nonpos env c p entry.action.amount hle] at hmd
  exact fail_not_ok hmd

theorem borrow_fail_zero_synced (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hpos : 0 ≤ entry.action.position.scaled_amount.val)
    (hz : entry.action.amount.val = 0) :
    ops.borrow.accounting env entry = .fail .assertionFailure := by
  unfold ops.borrow.accounting ops.load_leg
  have ha : entry.action.amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
  have hp : entry.action.position.scaled_amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
  simp [validation.require_nonneg_amount, massert, ha, hp, hsync, ray_from_same,
    mint_debt_fail_nonpos env c _ entry.action.amount (by omega)]

/-- **`repay` fail-closed on negative / `i128::MIN` amount or negative `scaled_amount`.** -/
theorem repay_fail_neg (env : Env) (action : types.pool.PoolAction)
    (hbad : action.amount.val < 0 ∨ action.position.scaled_amount.val < 0) :
    ops.repay.accounting env action = .fail .assertionFailure := by
  unfold ops.repay.accounting
  simp [load_leg_fail_neg env action hbad]

theorem repay_fail_min_amount (env : Env) (action : types.pool.PoolAction)
    (hmin : action.amount = core.num.I128.MIN) :
    ops.repay.accounting env action = .fail .assertionFailure :=
  repay_fail_neg env action (.inl (by rw [hmin, i128_min_val]; norm_num))

/-- **`net_settle` fail-closed on negative / `i128::MIN` amount or negative scaled positions.** -/
theorem net_settle_fail_neg (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (hbad : entry.amount.val < 0 ∨ entry.supply_position.scaled_amount.val < 0 ∨
      entry.debt_position.scaled_amount.val < 0) :
    ops.net_settle.apply env entry = .fail .assertionFailure := by
  unfold ops.net_settle.apply
  by_cases ha : entry.amount.val < 0
  · simp [require_nonneg_amount_fail_neg env ha]
  · have hok1 : validation.require_nonneg_amount env entry.amount = ok () := by
      unfold validation.require_nonneg_amount
      have hge : entry.amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
      simp [massert, hge]
    by_cases hs : entry.supply_position.scaled_amount.val < 0
    · simp [hok1, require_nonneg_amount_fail_neg env hs]
    · have hok2 : validation.require_nonneg_amount env entry.supply_position.scaled_amount = ok () := by
        unfold validation.require_nonneg_amount
        have hge : entry.supply_position.scaled_amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
        simp [massert, hge]
      have hd : entry.debt_position.scaled_amount.val < 0 := by omega
      simp [hok1, hok2, require_nonneg_amount_fail_neg env hd]

theorem net_settle_fail_min_amount (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (hmin : entry.amount = core.num.I128.MIN) :
    ops.net_settle.apply env entry = .fail .assertionFailure :=
  net_settle_fail_neg env entry (.inl (by rw [hmin, i128_min_val]; norm_num))

/-- **`seize` fail-closed on negative / `i128::MIN` `scaled_amount`.** -/
theorem seize_fail_neg (env : Env) (entry : types.pool.PoolSeizeEntry)
    (hneg : entry.position.scaled_amount.val < 0) :
    ops.seize.apply env entry = .fail .assertionFailure := by
  unfold ops.seize.apply
  simp [require_nonneg_amount_fail_neg env hneg]

theorem seize_fail_min_scaled (env : Env) (entry : types.pool.PoolSeizeEntry)
    (hmin : entry.position.scaled_amount = core.num.I128.MIN) :
    ops.seize.apply env entry = .fail .assertionFailure :=
  seize_fail_neg env entry (by rw [hmin, i128_min_val]; norm_num)

/-- **`recapitalize` fail-closed on negative / `i128::MIN` `amount`.** -/
theorem recapitalize_fail_neg (env : Env) (k : types.pool.HubAssetKey) (amount : Std.I128)
    (hneg : amount.val < 0) :
    ops.recapitalize.accounting env k amount = .fail .assertionFailure := by
  unfold ops.recapitalize.accounting
  simp [require_nonneg_amount_fail_neg env hneg]

theorem recapitalize_fail_min_amount (env : Env) (k : types.pool.HubAssetKey) :
    ops.recapitalize.accounting env k core.num.I128.MIN = .fail .assertionFailure :=
  recapitalize_fail_neg env k core.num.I128.MIN (by rw [i128_min_val]; norm_num)

/-- **`strategy` fail-closed on negative / `i128::MIN` amount or negative `scaled_amount`.** -/
theorem strategy_fail_neg (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (hbad : action.amount.val < 0 ∨ action.position.scaled_amount.val < 0) :
    ops.strategy.accounting env action charge = .fail .assertionFailure := by
  unfold ops.strategy.accounting
  by_cases ha : action.amount.val < 0
  · simp [require_nonneg_amount_fail_neg env ha]
  · have hs : action.position.scaled_amount.val < 0 := by omega
    have hok : validation.require_nonneg_amount env action.amount = ok () := by
      unfold validation.require_nonneg_amount
      have hge : action.amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
      simp [massert, hge]
    simp [hok, require_nonneg_amount_fail_neg env hs]

theorem strategy_fail_min_amount (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (hmin : action.amount = core.num.I128.MIN) :
    ops.strategy.accounting env action charge = .fail .assertionFailure :=
  strategy_fail_neg env action charge (.inl (by rw [hmin, i128_min_val]; norm_num))

/-- **`strategy` fails closed on `amount = 0` (and any `amount ≤ 0`)**: never returns `ok`,
and fails with `.assertionFailure` whenever `ops.synced_market` succeeds (and `flashloan_fee ≤ 10000`). -/
theorem strategy_fail_nonpos_no_ok (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (hle : action.amount.val ≤ 0) (r : ops.strategy.StrategyOutcome)
    (h : ops.strategy.accounting env action charge = ok r) : False := by
  unfold ops.strategy.accounting at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨c, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  rw [ray_from_same, bind_ok] at h
  obtain ⟨⟨c1, p1⟩, hmd, _⟩ := bind_eq_ok h
  rw [mint_debt_fail_nonpos env c _ action.amount hle] at hmd
  exact fail_not_ok hmd

private theorem bps_from_into_eq {T : Type _} (f : T → Result Std.I128) (x : T) :
    math.fp.Bps.from (core.convert.IntoFrom ⟨f⟩) x = (do let i ← f x; ok i) := rfl

private theorem compute_fee_zero_cases (env : Env) (c : market_cache.Cache) (charge : Bool)
    (amount : Std.I128) (hz : amount.val = 0) (hbps : c.params.flashloan_fee.val ≤ 10000) :
    (0 < c.params.flashloan_fee.val ∧ charge = true →
      ops.strategy.compute_fee env c amount charge = .fail .assertionFailure) ∧
    (¬ (0 < c.params.flashloan_fee.val ∧ charge = true) →
      ops.strategy.compute_fee env c amount charge = ok 0#i128) := by
  cases charge with
  | false =>
    refine ⟨fun h => absurd h.2 (by simp), fun _ => by simp [ops.strategy.compute_fee]⟩
  | true =>
    unfold ops.strategy.compute_fee
    simp only [market_cache.Cache.impl.params, ↓reduceIte, bind_ok]
    rw [I128.Insts.CoreConvertFromU32.eq_def, bps_from_into_eq]
    obtain ⟨k, hkf, hkv⟩ := SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok
      (SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec c.params.flashloan_fee)
    rw [show I128.Insts.CoreConvertFromU32.from c.params.flashloan_fee = ok k from hkf, bind_ok]
    have hk0 : 0 ≤ k.val := by rw [hkv]; omega
    have hkle : k.val ≤ 10000 := by rw [hkv]; omega
    obtain ⟨fee, hfeef, h, hh, _, _, hfeeEq⟩ := spec_imp_eq_ok
      (flash_loan_fee_on_spec env k amount hk0 hkle (by omega))
    simp only [bind_ok]
    rw [hfeef, bind_ok]
    have hh0' : h = 0 := by unfold IsHalfUp at hh; rw [hz, zero_mul] at hh; omega
    constructor
    · intro ⟨hpos, _⟩
      have hkpos : 0 < k.val := by rw [hkv]; exact Nat.cast_pos.mpr hpos
      have hfee1 : fee.val = 1 := by rw [hfeeEq]; simp [hkpos, hh0']
      have hnotle : ¬ (fee <= amount) := by simp [IScalar.le_equiv]; omega
      simp only [massert, hnotle, ↓reduceIte, bind_fail]
    · intro hnot
      have h0n : c.params.flashloan_fee.val = 0 := by
        by_contra hpos
        exact hnot ⟨Nat.pos_of_ne_zero hpos, trivial⟩
      have hk0' : k.val = 0 := by rw [hkv, h0n]; rfl
      have hfee0 : fee.val = 0 := by rw [hfeeEq]; simp [hk0', hh0']
      have hfeeZ : fee = 0#i128 := IScalar.eq_of_val_eq (by simpa using hfee0)
      have hle' : 0#i128 ≤ amount := by simp [IScalar.le_equiv]; omega
      simp [massert, hfeeZ, hle']

theorem strategy_fail_zero_synced (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (c : market_cache.Cache) (hren : ops.renewed_market env action.hub_asset = ok c)
    (hpos : 0 ≤ action.position.scaled_amount.val)
    (hbps : c.params.flashloan_fee.val ≤ 10000)
    (hz : action.amount.val = 0) :
    ops.strategy.accounting env action charge = .fail .assertionFailure := by
  have ha : validation.require_nonneg_amount env action.amount = ok () := by
    unfold validation.require_nonneg_amount
    have hge : action.amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
    simp [massert, hge]
  have hp : validation.require_nonneg_amount env action.position.scaled_amount = ok () := by
    unfold validation.require_nonneg_amount
    have hge : action.position.scaled_amount >= 0#i128 := by simp [IScalar.le_equiv]; omega
    simp [massert, hge]
  have hcf := compute_fee_zero_cases env c charge action.amount hz hbps
  unfold ops.strategy.accounting
  rw [ha, bind_ok, hp, bind_ok, hren, bind_ok]
  by_cases hbranch : 0 < c.params.flashloan_fee.val ∧ charge = true
  · rw [hcf.1 hbranch, bind_fail]
  · rw [hcf.2 hbranch, bind_ok, ray_from_same, bind_ok,
      mint_debt_fail_nonpos env c _ action.amount (by omega), bind_fail]

/-- **`flash::terms` fail-closed on negative / `i128::MIN` `amount`.** -/
theorem flash_terms_fail_neg (env : Env) (amount : Std.I128) (fee_bps : Std.U32)
    (pre : Std.I128) (hneg : amount.val < 0) :
    ops.flash.terms env amount fee_bps pre = .fail .assertionFailure := by
  unfold ops.flash.terms
  obtain ⟨k, hkf, _⟩ := SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok
    (SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec fee_bps)
  rw [show I128.Insts.CoreConvertFromU32.from fee_bps = ok k from hkf, bind_ok, bps_from_same, bind_ok]
  unfold math.fp.Bps.flash_loan_fee_on math.fp.Bps.apply_to math.fp_core.mul_div_half_up
    math.fp_core.require_nonzero_divisor math.fp.Bps.raw
  have hbpsNz : ¬ (constants.shared.BPS = 0#i128) := by
    intro h0
    have hv : (constants.shared.BPS).val = (0#i128).val := by rw [h0]
    rw [bps_val] at hv; simp at hv
  have hnotGe : ¬ (amount >= 0#i128) := by simp [IScalar.le_equiv]; omega
  simp [massert, hbpsNz, hnotGe]

theorem flash_terms_fail_min_amount (env : Env) (fee_bps : Std.U32) (pre : Std.I128) :
    ops.flash.terms env core.num.I128.MIN fee_bps pre = .fail .assertionFailure :=
  flash_terms_fail_neg env core.num.I128.MIN fee_bps pre (by rw [i128_min_val]; norm_num)

/-- **`flash::book_fee` and `flash::finalize` fail closed on negative `fee`** (never return `ok`). -/
theorem flash_book_fee_fail_neg (c : market_cache.Cache) (fee : Std.I128) (hneg : fee.val < 0)
    (c' : market_cache.Cache) (h : ops.flash.book_fee c fee = ok c') : False := by
  unfold ops.flash.book_fee at h
  simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok] at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨c1, _, hc2⟩ := bind_eq_ok h
  have ⟨h0, _⟩ := (credit_cash_spec c1 fee).1.mp ⟨c', hc2⟩
  omega

theorem flash_finalize_fail_neg (env : Env) (c : market_cache.Cache) (fee : Std.I128)
    (hneg : fee.val < 0) (c' : market_cache.Cache) (h : ops.flash.finalize env c fee = ok c') :
    False := by
  unfold ops.flash.finalize at h
  obtain ⟨c1, hb, _⟩ := bind_eq_ok h
  exact flash_book_fee_fail_neg c fee hneg c1 hb

end PoolAeneas.Proofs
