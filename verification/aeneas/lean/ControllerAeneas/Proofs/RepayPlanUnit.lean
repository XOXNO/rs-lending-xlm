import ControllerAeneas.Proofs.RepayPlanExcess
import ControllerAeneas.Proofs.EstimateBasic
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (bind_eq_ok i128_bounds)
set_option maxRecDepth 20000
set_option maxHeartbeats 4000000
namespace ControllerAeneas.Proofs
def unitUsd (dec : Nat) (p : Int) : Int := huD (10^(18 - dec) * p) (10^18)
theorem unitUsd_nonneg (dec : Nat) (p : Int) (hp : 0 ≤ p) : 0 ≤ unitUsd dec p :=
  rp_huD_nonneg (by norm_num) (by positivity)
theorem unitUsd_le (dec : Nat) (p : Int) (hp : 0 ≤ p) : unitUsd dec p ≤ p := by
  apply rp_huD_le_of (by norm_num)
  have : (10:Int)^(18 - dec) ≤ 10^18 := pow_le_pow_right₀ (by norm_num) (by omega)
  nlinarith
theorem unit_value_spec (env : Env) (dec : Std.U32) (p : math.fp.Wad) (hdec : dec.val ≤ 18) (hp : 0 ≤ p.val) :
    (do let w ← math.fp.Wad.from_token env 1#i128 dec
        math.fp.Wad.mul w env p) ⦃ u => u.val = unitUsd dec.val p.val ⦄ := by
  have hpow : (10:Int)^(18 - dec.val) ≤ 10^18 := pow_le_pow_right₀ (by norm_num) (by omega)
  have hpos : (0:Int) < 10^(18 - dec.val) := by positivity
  step with from_token_spec env 1#i128 dec hdec (by simp; constructor <;> nlinarith) as ⟨w, hw⟩
  have hw' : w.val = 10^(18 - dec.val) := by simpa using hw
  have hpb := i128_bounds p; have hule := unitUsd_le dec.val p.val hp
  step with rp_mul_spec env w p (by omega) hp (by rw [hw']; unfold unitUsd at hule; omega) as ⟨u, hu⟩
  rw [hu, hw']; rfl
private theorem unit_value_ok (env : Env) (dec : Std.U32) (p : math.fp.Wad) (hdec : dec.val ≤ 18)
    (hp : 0 ≤ p.val) : ∃ w u, math.fp.Wad.from_token env 1#i128 dec = ok w ∧
      math.fp.Wad.mul w env p = ok u ∧ u.val = unitUsd dec.val p.val := by
  obtain ⟨u, hu, huv⟩ := spec_imp_eq_ok (unit_value_spec env dec p hdec hp)
  obtain ⟨w, hw, hmul⟩ := bind_eq_ok hu; exact ⟨w, u, hw, hmul, huv⟩
theorem rp_unit_fit (dec : Nat) (w p : Int) (hw : w = 10^(18 - dec)) (hdec : dec ≤ 18)
    (hp : 0 ≤ p) (hpb : p < 2^127) : 0 ≤ w ∧ huD (w * p) (10^18) < 2^127 ∧ huD (w * p) (10^18) = unitUsd dec p := by
  let _ := hdec; have hule := unitUsd_le dec p hp; subst hw
  exact ⟨by positivity, by unfold unitUsd at hule; omega, rfl⟩
def legUnit (e : types.RepayEntry) : Int := unitUsd e.feed.asset_decimals.val e.feed.price_wad.val
theorem one_unit_leg_loop_cons (env : Env) (e : types.RepayEntry) (l : List types.RepayEntry) (acc : math.fp.Wad) :
    positions.liquidation.math.one_unit_per_leg_usd_loop (e :: l) env acc = (do
      let w ← math.fp.Wad.from_token env 1#i128 e.feed.asset_decimals
      let unit ← math.fp.Wad.mul w env e.feed.price_wad
      let t ← math.fp.Wad.checked_add acc env unit
      positions.liquidation.math.one_unit_per_leg_usd_loop l env t) := by
  conv => lhs; unfold positions.liquidation.math.one_unit_per_leg_usd_loop; rw [loop]
  simp [positions.liquidation.math.one_unit_per_leg_usd_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    positions.liquidation.math.one_unit_per_leg_usd_loop]
theorem one_unit_leg_loop_nil (env : Env) (acc : math.fp.Wad) :
    positions.liquidation.math.one_unit_per_leg_usd_loop [] env acc = ok acc := by
  unfold positions.liquidation.math.one_unit_per_leg_usd_loop; rw [loop]
  simp [positions.liquidation.math.one_unit_per_leg_usd_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
theorem one_unit_leg_loop_spec (env : Env) : ∀ (l : List types.RepayEntry) (acc : math.fp.Wad),
      (∀ e ∈ l, e.feed.asset_decimals.val ≤ 18 ∧ 0 ≤ e.feed.price_wad.val) →
      0 ≤ acc.val → acc.val + lsum legUnit l < 2^127 → positions.liquidation.math.one_unit_per_leg_usd_loop l env acc
        ⦃ r => r.val = acc.val + lsum legUnit l ⦄
  | [], acc, _, _, _ => by simp [one_unit_leg_loop_nil]
  | e :: l, acc, hok, h0, hfit => by
    obtain ⟨hdec, hp⟩ := hok e (by simp)
    have hu0 : 0 ≤ legUnit e := unitUsd_nonneg _ _ hp
    have hrest0 : 0 ≤ lsum legUnit l := List.sum_nonneg fun x hx => by
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact unitUsd_nonneg _ _ (hok y (by simp [hy])).2
    rw [lsum_cons] at hfit; rw [one_unit_leg_loop_cons]
    obtain ⟨w, u, hw, hmul, hu⟩ := unit_value_ok env e.feed.asset_decimals e.feed.price_wad hdec hp
    change u.val = legUnit e at hu; simp only [hw, hmul, bind_ok]; unfold math.fp.Wad.checked_add
    step with checked_add_raw_spec env acc u (by rw [hu]; constructor <;> linarith) as ⟨t, ht⟩
    refine WP.spec_mono (one_unit_leg_loop_spec env l t (fun x hx => hok x (by simp [hx]))
      (by linarith) (by linarith)) fun r hr => by rw [hr, ht, hu, lsum_cons]; ring
theorem one_unit_per_leg_usd_spec (env : Env) (l : List types.RepayEntry)
    (hok : ∀ e ∈ l, e.feed.asset_decimals.val ≤ 18 ∧ 0 ≤ e.feed.price_wad.val) (hfit : lsum legUnit l < 2^127) :
    positions.liquidation.math.one_unit_per_leg_usd env l ⦃ r => r.val = lsum legUnit l ⦄ := by
  unfold positions.liquidation.math.one_unit_per_leg_usd
  simp only [controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok]
  exact WP.spec_mono (one_unit_leg_loop_spec env l math.fp.Wad.ZERO hok (by rw [rp_zero_val])
    (by simpa [rp_zero_val] using hfit)) fun r hr => by rw [hr, rp_zero_val, zero_add]
theorem rp_cached_price_spec (ctx : context.Context) (a : controller_soroban_sdk_aeneas_shim.Address)
    (raw : types.PriceFeedRaw) (h : mapLookup ctx.token_prices a = some raw) :
    context.Context.cached_price ctx a ⦃ r =>
      r = (types.PriceFeed.mk raw.price_wad raw.asset_decimals raw.timestamp, ctx) ⦄ := by
  rw [cached_price_ok ctx a raw h]; simp
theorem rp_cached_market_index_spec (ctx : context.Context) (k : types.HubAssetKey)
    (raw : types.MarketIndexRaw) (h : mapLookup ctx.market_indexes k = some raw) :
    context.Context.cached_market_index ctx k ⦃ r =>
      r = (types.MarketIndex.mk raw.borrow_index raw.supply_index, ctx) ⦄ := by
  rw [cached_market_index_ok ctx k raw h]; simp
noncomputable def keyUnit (ctx : context.Context) (k : types.HubAssetKey) : Int :=
  match mapLookup ctx.token_prices k.asset with
  | some r => unitUsd r.asset_decimals.val r.price_wad.val
  | none => 0
def UnitKeyOK (ctx : context.Context) (k : types.HubAssetKey) : Prop :=
  ∃ r, mapLookup ctx.token_prices k.asset = some r ∧ r.asset_decimals.val ≤ 18 ∧ 0 ≤ r.price_wad.val
theorem keyUnit_nonneg (ctx : context.Context) (k : types.HubAssetKey) (h : UnitKeyOK ctx k) : 0 ≤ keyUnit ctx k := by
  obtain ⟨r, hr, -, hp⟩ := h; simp only [keyUnit, hr]; exact unitUsd_nonneg _ _ hp
theorem one_unit_debt_loop_spec (env : Env) (ctx : context.Context) :
    ∀ (l : List types.HubAssetKey) (acc : math.fp.Wad),
      (∀ k ∈ l, UnitKeyOK ctx k) → 0 ≤ acc.val → acc.val + lsum (keyUnit ctx) l < 2^127 →
      positions.liquidation.math.one_unit_per_debt_leg_usd_loop l env ctx acc
        ⦃ r => r.1.val = acc.val + lsum (keyUnit ctx) l ∧ r.2 = ctx ⦄
  | [], acc, _, _, _ => by
    unfold positions.liquidation.math.one_unit_per_debt_leg_usd_loop; rw [loop]
    simp [positions.liquidation.math.one_unit_per_debt_leg_usd_loop.body,
      controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
  | k :: l, acc, hok, h0, hfit => by
    obtain ⟨r, hr, hdec, hp⟩ := hok k (by simp)
    have hu0 : 0 ≤ keyUnit ctx k := keyUnit_nonneg ctx k ⟨r, hr, hdec, hp⟩
    have hrest0 : 0 ≤ lsum (keyUnit ctx) l := List.sum_nonneg fun x hx => by
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact keyUnit_nonneg ctx y (hok y (by simp [hy]))
    have hku : keyUnit ctx k = unitUsd r.asset_decimals.val r.price_wad.val := by simp [keyUnit, hr]
    rw [lsum_cons] at hfit
    unfold positions.liquidation.math.one_unit_per_debt_leg_usd_loop; rw [loop]; dsimp only
    rw [positions.liquidation.math.one_unit_per_debt_leg_usd_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    step with rp_cached_price_spec ctx k.asset r hr as ⟨fc, hfc⟩; subst hfc
    obtain ⟨w, u, hw, hmul, hu⟩ := unit_value_ok env r.asset_decimals r.price_wad hdec hp
    simp only [Std.uncurry_apply_pair, hw, hmul, bind_ok]; unfold math.fp.Wad.checked_add
    step with checked_add_raw_spec env acc u (by rw [hu, ← hku]; constructor <;> linarith) as ⟨t, ht⟩
    have := one_unit_debt_loop_spec env ctx l t (fun x hx => hok x (by simp [hx]))
      (by linarith) (by linarith)
    unfold positions.liquidation.math.one_unit_per_debt_leg_usd_loop at this
    exact WP.spec_mono this fun res ⟨h1, h2⟩ => ⟨by rw [h1, ht, hu, lsum_cons, hku]; ring, h2⟩
theorem one_unit_per_debt_leg_usd_spec (env : Env) (acc : types.Account) (ctx : context.Context)
    (hok : ∀ k ∈ (acc.borrow_positions : List _).map Prod.fst, UnitKeyOK ctx k)
    (hfit : lsum (keyUnit ctx) ((acc.borrow_positions : List _).map Prod.fst) < 2^127) :
    positions.liquidation.math.one_unit_per_debt_leg_usd env acc ctx ⦃ r =>
      r.1.val = lsum (keyUnit ctx) ((acc.borrow_positions : List _).map Prod.fst) ∧ r.2 = ctx ⦄ := by
  unfold positions.liquidation.math.one_unit_per_debt_leg_usd
  simp only [controller_soroban_sdk_aeneas_shim.Map.keys, SorobanLeanAeneas.SdkModels.Map.keys, bind_ok,
    controller_soroban_sdk_aeneas_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter]
  exact WP.spec_mono (one_unit_debt_loop_spec env ctx _ math.fp.Wad.ZERO hok (by rw [rp_zero_val])
    (by simpa [rp_zero_val] using hfit)) fun r ⟨hr, hc⟩ => ⟨by rw [hr, rp_zero_val, zero_add], hc⟩
theorem rp_ray_mul_spec (env : Env) (a b : math.fp.Ray) (ha : 0 ≤ a.val) (hb : 0 ≤ b.val)
    (hfit : huD (a.val * b.val) (10^27) < 2^127) :
    math.fp.Ray.mul a env b ⦃ r => r.val = huD (a.val * b.val) (10^27) ⦄ := by
  unfold math.fp.Ray.mul
  obtain ⟨q, hq⟩ := IsHalfUp.exists (a.val * b.val) (10^27) (by norm_num)
  have hqe : q = huD (a.val * b.val) (10^27) := isHalfUp_eq (by norm_num) hq
  step with mul_div_half_up_spec env a b constants.production.shared.RAY ha hb
    (by rw [RAY_val]; norm_num) ⟨q, by rwa [RAY_val], by rwa [hqe]⟩ as ⟨r, hr⟩
  rw [RAY_val] at hr; exact isHalfUp_eq (by norm_num) hr
structure WholeUnitDom (ctx : context.Context) (acc : types.Account)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (q : math.fp.Wad) (b : math.fp.Bps) :
    Prop where
  q0 : 0 ≤ q.val
  qD : q.val < snap.total_debt.val
  Dmax : snap.total_debt.val ≤ 10^36
  b0 : 0 ≤ b.val
  bmax : b.val ≤ 10^8
  slen : (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).length < 2^32
  supply : ∀ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
    ∃ pr ix, mapLookup ctx.token_prices e.1.asset = some pr ∧
      mapLookup ctx.market_indexes e.1 = some ix ∧
      pr.asset_decimals.val ≤ 18 ∧ 0 ≤ pr.price_wad.val ∧ pr.price_wad.val ≤ 10^36 ∧
      0 ≤ e.2.scaled_amount.val ∧ 0 ≤ ix.supply_index.val ∧
      e.2.scaled_amount.val * ix.supply_index.val ≤ 2^126 * 10^27
  borrow : ∀ k ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst,
    UnitKeyOK ctx k
  qfit : q.val * (10^18 + b.val * 10^14) ≤ 2^126 * 10^18
  ufit : snap.total_debt.val +
    lsum (keyUnit ctx) ((acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst) < 2^127
def WholeUnitRaised (q D U u opb r : Int) : Prop :=
  huD (q * opb) (10^18) < u + max (u / 10^6) 1 ∧
  ((r = D ∧ (D + U) * opb ≤ u * 10^18) ∨
   (IsCeil ((u + max (u / 10^6) 1) * 10^18) opb r ∧ r < D ∧ u * 10^18 < (D + U) * opb))
theorem raised_ge_quote {q D U u opb r : Int} (hopb : 0 < opb) (hq : 0 ≤ q)
    (hqD : q < D) (h : WholeUnitRaised q D U u opb r) : q ≤ r := by
  let _ := hq
  obtain ⟨hlt, h | ⟨hc, _, -⟩⟩ := h
  · rw [h.1]; exact hqD.le
  · obtain ⟨hq', hhq⟩ := IsHalfUp.exists (q * opb) (10^18) (by norm_num)
    have h2 := IsHalfUp.lt_mul hhq; rw [isHalfUp_eq (by norm_num) hhq] at h2
    have h3 : q * opb < r * opb := by linarith [((isCeil_pos hopb).mp hc).1, show q * opb < (u + max (u / 10^6) 1) * 10^18 by nlinarith]
    by_contra hc2; linarith [mul_le_mul_of_nonneg_right (show r ≤ q by omega) hopb.le]
theorem whole_unit_repayment_spec (env : Env) (acc : types.Account)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (q : math.fp.Wad) (b : math.fp.Bps)
    (ctx : context.Context) (hd : WholeUnitDom ctx acc snap q b) :
    positions.liquidation.math.whole_unit_repayment env acc snap q b ctx ⦃ r =>
      r.2 = ctx ∧ q.val ≤ r.1.val ∧ r.1.val ≤ snap.total_debt.val ∧ (r.1.val ≠ q.val → ∃ k raw pr,
        (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)) = [(k, raw)] ∧
        mapLookup ctx.token_prices k.asset = some pr ∧ pr.asset_decimals.val < 3 ∧
        WholeUnitRaised q.val snap.total_debt.val
          (lsum (keyUnit ctx) ((acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst))
          (unitUsd pr.asset_decimals.val pr.price_wad.val) (10^18 + b.val * 10^14) r.1.val) ⦄ := by
  obtain ⟨hq0, hqD, hDmax, hb0, hbmax, hslen, hsup, hbor, hqfit, hufit⟩ := hd
  unfold positions.liquidation.math.whole_unit_repayment
  simp only [controller_soroban_sdk_aeneas_shim.Map.len, SorobanLeanAeneas.SdkModels.Map.len, UScalar.tryMk]
  have hk := UScalar.tryMkOpt_eq .U32
    (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).length
  cases hko : UScalar.tryMkOpt .U32
    (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).length with
  | none => exfalso; rw [hko] at hk; apply hk; simp [UScalar.inBounds, UScalarTy.numBits]; omega
  | some n =>
  rw [hko] at hk; obtain ⟨hn, -⟩ := hk; simp only [Result.ofOption, bind_ok]
  by_cases hl1 : (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).length = 1
  swap
  · simp only [show (n != 1#u32) = true by simp only [bne_iff_ne, ne_eq]; intro h; apply hl1; rw [← hn, h]; rfl, ↓reduceIte]
    exact (WP.spec_ok _).mpr ⟨rfl, le_refl _, hqD.le, fun h => absurd rfl h⟩
  simp only [show (n != 1#u32) = false from bne_eq_false_iff_eq.mpr (UScalar.eq_of_val_eq (by rw [hn, hl1]; rfl)),
    Bool.false_eq_true, ↓reduceIte]
  obtain ⟨⟨k, raw⟩, he⟩ := List.length_eq_one_iff.mp hl1
  obtain ⟨pr, ix, hpr, hix, hdec, hp0, hpmax, hs0, hi0, hsi⟩ := hsup (k, raw) (by rw [he]; simp)
  simp only at hpr hix hs0 hsi
  step with iter_typed_positions_spec acc.supply_positions as ⟨vi, hvi⟩; rw [he] at hvi
  obtain ⟨⟨k', pos⟩, rfl, hkk, hsc, -⟩ : ∃ t, vi = [t] ∧ TypedOf (k, raw) t := by
    cases hvi with | cons h1 h2 => cases h2; exact ⟨_, rfl, h1⟩
  simp only at hkk hsc; subst hkk
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok,
    Std.uncurry_apply_pair, cached_price_ok ctx k'.asset pr hpr]
  by_cases hd3 : 3 ≤ pr.asset_decimals.val
  · simp only [show pr.asset_decimals >= constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS by
      unfold constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS; simp [UScalar.le_equiv]; omega, ↓reduceIte]
    exact (WP.spec_ok _).mpr ⟨rfl, le_refl _, hqD.le, fun h => absurd rfl h⟩
  simp only [show ¬ (pr.asset_decimals >= constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS) by
    unfold constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS; simp [UScalar.le_equiv]; omega,
    ↓reduceIte, cached_market_index_ok ctx k' ix hix, bind_ok, Std.uncurry_apply_pair, hsc]
  have hRfit : huD (raw.scaled_amount.val * ix.supply_index.val) (10^27) < 2^127 := by
    linarith [rp_huD_le_of (n := raw.scaled_amount.val * ix.supply_index.val) (d := 10^27) (c := 2^126) (by norm_num) (by linarith)]
  step with rp_ray_mul_spec env raw.scaled_amount ix.supply_index hs0 hi0 hRfit as ⟨rr, hrr⟩
  step with ray_to_asset_floor_spec env rr pr.asset_decimals (by omega) as ⟨hu, hhu⟩
  by_cases hh1 : hu.val < 1
  · simp only [show hu < 1#i128 by simp [IScalar.lt_equiv]; omega, ↓reduceIte]
    exact (WP.spec_ok _).mpr ⟨rfl, le_refl _, hqD.le, fun h => absurd rfl h⟩
  simp only [show ¬ (hu < 1#i128) by simp [IScalar.lt_equiv]; omega, ↓reduceIte]
  step with bps_to_wad_spec env b hb0 hbmax as ⟨w, hw⟩; unfold math.fp.Wad.checked_add
  step with checked_add_raw_spec env math.fp.Wad.ONE w
    (by rw [rp_one_val, hw]; constructor <;> nlinarith) as ⟨opb, hopb⟩
  rw [rp_one_val, hw] at hopb
  have hopb0 : 0 < opb.val := by rw [hopb]; nlinarith
  obtain ⟨w1, uu, hw1, hmul1, huu⟩ := unit_value_ok env pr.asset_decimals pr.price_wad (by omega) hp0
  simp only [hw1, hmul1, bind_ok]
  have hu0 : 0 ≤ uu.val := by rw [huu]; exact unitUsd_nonneg _ _ hp0
  have hule : uu.val ≤ 10^36 := by rw [huu]; exact le_trans (unitUsd_le _ _ hp0) hpmax
  have hmf : IsFloor (uu.val * 1) 1000000 (uu.val / 10^6) := by
    have h := tdiv_isFloor_of_nonneg uu.val (10^6) (by norm_num) hu0
    rw [Int.tdiv_eq_ediv_of_nonneg hu0] at h; simpa using h
  have hdiv0 := Int.ediv_nonneg hu0 (by norm_num : (0:Int) ≤ 10^6)
  have hdivle := Int.ediv_le_self (10^6) hu0
  unfold math.fp.Wad.div_by_int_floor
  step with mul_div_floor_spec env uu 1#i128 1000000#i128 (by norm_num)
    ⟨uu.val / 10^6, hmf, by omega, by omega⟩ as ⟨i2, hi2⟩
  have hi2' : i2.val = uu.val / 10^6 := IsFloor.unique (by norm_num) hi2 hmf
  simp only [math.fp.Wad.from, core.convert.IntoFrom.into,
    show core.convert.num.FromI128I32.from 1#i32 = (1#i128 : Std.I128) from rfl, wad_max, bind_ok]
  have hmx : (core.cmp.impls.OrdI128.max i2 1#i128).val = max (uu.val / 10^6) 1 := by
    rw [core.cmp.impls.OrdI128.max_val, hi2']; simp
  have hmx_le : max (uu.val / 10^6) 1 ≤ uu.val + 1 := max_le (by omega) (by omega)
  have hmx_ge : 1 ≤ max (uu.val / 10^6) 1 := le_max_right _ _
  step with checked_add_raw_spec env uu (core.cmp.impls.OrdI128.max i2 1#i128)
    (by rw [hmx]; omega) as ⟨m, hm⟩
  rw [hmx] at hm
  have hqbfit : huD (q.val * opb.val) (10^18) < 2^127 := by
    linarith [rp_huD_le_of (n := q.val * opb.val) (d := 10^18) (c := 2^126) (by norm_num) (by rw [hopb]; linarith)]
  step with rp_mul_spec env q opb hq0 hopb0.le hqbfit as ⟨qb, hqb⟩
  simp only [wad_ge, bind_ok]
  by_cases hcov : m.val ≤ qb.val
  · rw [ite_eq_left (by simpa using hcov)]
    exact (WP.spec_ok _).mpr ⟨rfl, le_refl _, hqD.le, fun h => absurd rfl h⟩
  rw [ite_eq_right (by simpa using hcov)]
  step with rp_div_floor_spec env uu opb hu0 hopb0 (by nlinarith) as ⟨uab, huab⟩
  have huab' := (isFloor_pos hopb0).mp huab
  have hU0 : 0 ≤ lsum (keyUnit ctx)
      ((acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst) :=
    List.sum_nonneg fun x hx => by obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact keyUnit_nonneg ctx y (hbor y hy)
  apply WP.spec_bind (one_unit_per_debt_leg_usd_spec env acc ctx hbor (by linarith))
  rintro ⟨w4, c4⟩ ⟨hw4, hc4⟩; simp only at hw4 hc4; subst c4
  step with checked_add_raw_spec env snap.total_debt w4 (by rw [hw4]; constructor <;> linarith) as ⟨fcc, hfcc⟩
  rw [hw4] at hfcc
  have hraisedpre : huD (q.val * opb.val) (10^18) < uu.val + max (uu.val / 10^6) 1 := by
    rw [← hqb, ← hm]; omega
  by_cases hfull : fcc.val ≤ uab.val
  · rw [ite_eq_left (by simpa using hfull)]; apply (WP.spec_ok _).mpr
    refine ⟨rfl, hqD.le, le_refl _, fun _ => ⟨k', raw, pr, he, hpr, by omega, ?_⟩⟩
    rw [← huu, ← hopb]
    exact ⟨hraisedpre, Or.inl ⟨rfl, by rw [← hfcc]; linarith [huab'.1, mul_le_mul_of_nonneg_right hfull hopb0.le]⟩⟩
  rw [ite_eq_right (by simpa using hfull)]
  step with rp_div_ceil_spec env m opb (by omega) hopb0 (by nlinarith) as ⟨ur, hur⟩
  by_cases hDur : snap.total_debt.val ≤ ur.val
  · rw [ite_eq_left (by simpa using hDur)]
    exact (WP.spec_ok _).mpr ⟨rfl, le_refl _, hqD.le, fun h => absurd rfl h⟩
  rw [ite_eq_right (by simpa using hDur)]; apply (WP.spec_ok _).mpr
  have hraised : WholeUnitRaised q.val snap.total_debt.val
      (lsum (keyUnit ctx) ((acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst))
      (unitUsd pr.asset_decimals.val pr.price_wad.val) (10^18 + b.val * 10^14) ur.val := by
    rw [← huu, ← hopb]
    refine ⟨hraisedpre, Or.inr ⟨by rwa [← hm], by omega, ?_⟩⟩
    rw [← hfcc]; linarith [huab'.2, mul_le_mul_of_nonneg_right (show uab.val + 1 ≤ fcc.val by omega) hopb0.le]
  exact ⟨rfl, raised_ge_quote (by positivity) hq0 hqD hraised, le_of_lt (not_le.mp hDur),
    fun _ => ⟨k', raw, pr, he, hpr, by omega, hraised⟩⟩
end ControllerAeneas.Proofs
