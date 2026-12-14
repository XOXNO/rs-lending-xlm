import ControllerAeneas.Proofs.RepayPlanArith
import SorobanLeanAeneas.ResultLemmas
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (i128_bounds)
set_option maxRecDepth 20000
set_option maxHeartbeats 4000000
namespace ControllerAeneas.Proofs
theorem keep_amount_arith {S p usd rem kw w0 fi amount : Int} (hS : 0 < S) (hp : 0 < p)
    (hkw : kw = usd - rem) (hw0 : IsFloor (kw * 10^18) p w0) (hfi : IsFloor w0 S fi)
    (hw0nn : 0 ≤ w0) (ham : 0 < amount) :
    0 ≤ min fi amount ∧ min fi amount ≤ amount ∧ min fi amount * S * p ≤ (usd - rem) * 10^18 := by
  have hw1' := (isFloor_pos hp).mp hw0; have hi' := (isFloor_pos hS).mp hfi
  refine ⟨le_min (IsFloor.nonneg_of hS hfi hw0nn) ham.le, min_le_right _ _, ?_⟩
  have h1 := mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_right (min_le_left fi amount) hS.le) hp.le
  have h3 := mul_le_mul_of_nonneg_right hi'.1 hp.le
  rw [← hkw]; linarith [hw1'.1]
theorem ceil_covered_arith {S p usd rem kw f v1 v2 amount : Int}
    (hkw : kw = usd - rem) (hk0 : 0 < kw) (hf0 : 0 ≤ f) (hv1 : v1 = f * S)
    (hv2 : v2 * 10^18 ≤ v1 * p ∧ v1 * p < v2 * 10^18 + 10^18) (hcv : kw ≤ v2) (ham : 0 < amount) :
    0 < min f amount ∧ min f amount ≤ amount ∧
      (min f amount = amount ∨ (usd - rem) * 10^18 ≤ min f amount * S * p) := by
  have hf1 : 1 ≤ f := by
    by_contra h; rw [show f = 0 by omega, zero_mul] at hv1; rw [hv1, zero_mul] at hv2; nlinarith [hv2.1]
  refine ⟨lt_min (by omega) ham, min_le_right _ _, ?_⟩
  rcases le_total f amount with hle | hle
  · right; rw [min_eq_left hle, ← hkw, ← hv1]
    linarith [hv2.1, mul_le_mul_of_nonneg_right hcv (by norm_num : (0:Int) ≤ 10^18)]
  · exact Or.inl (min_eq_right hle)
theorem ceil_uncovered_arith {S p usd rem kw w0 f amount : Int} {f1 : Int} (hp : 0 < p)
    (hkw : kw = usd - rem) (hw : w0 * p ≤ kw * 10^18 ∧ kw * 10^18 < w0 * p + p)
    (hf : f * S ≤ w0 ∧ w0 < f * S + S) (hf0 : 0 ≤ f) (hf1 : f1 = f + 1) (ham : 0 < amount) :
    0 < min f1 amount ∧ min f1 amount ≤ amount ∧
      (min f1 amount = amount ∨ (usd - rem) * 10^18 ≤ min f1 amount * S * p) := by
  refine ⟨lt_min (by omega) ham, min_le_right _ _, ?_⟩
  rcases le_total f1 amount with hle | hle
  · right; rw [min_eq_left hle, ← hkw, hf1]
    linarith [hw.2, mul_le_mul_of_nonneg_right (show w0 + 1 ≤ (f + 1) * S by linarith [hf.2]) hp.le]
  · exact Or.inl (min_eq_right hle)
theorem keep_amount_spec (env : Env) (usd rem price : math.fp.Wad) (dec : Std.U32) (amount : Std.I128)
    (hrem : 0 ≤ rem.val) (hlt : rem.val < usd.val) (hp : 0 < price.val) (hdec : dec.val ≤ 18)
    (hfit : usd.val * 10^18 ≤ (2^127 - 1) * price.val) (ham : 0 < amount.val) :
    (do let w ← math.fp.Wad.checked_sub usd env rem
        let w1 ← math.fp.Wad.div_floor w env price
        let i ← math.fp.Wad.to_token_floor w1 env dec
        ok (core.cmp.impls.OrdI128.min i amount)) ⦃ a =>
      0 ≤ a.val ∧ a.val ≤ amount.val ∧
      a.val * 10^(18 - dec.val) * price.val ≤ (usd.val - rem.val) * 10^18 ⦄ := by
  unfold math.fp.Wad.checked_sub
  step with checked_sub_nonneg_spec env usd rem hrem hlt.le as ⟨w, hw⟩
  have hw0 : 0 ≤ w.val := by linarith
  step with rp_div_floor_spec env w price hw0 hp (by rw [hw]; nlinarith) as ⟨w1, hw1⟩
  have hw10 : 0 ≤ w1.val := IsFloor.nonneg_of hp hw1 (by positivity)
  step with rp_to_token_floor_spec env w1 dec hdec hw10 as ⟨i, hi⟩
  simp only [WP.spec_ok, core.cmp.impls.OrdI128.min_val]
  exact keep_amount_arith (by positivity) hp hw hw1 hi hw10 ham
theorem ceil_amount_spec (env : Env) (usd rem price : math.fp.Wad) (dec : Std.U32) (amount : Std.I128)
    (hrem : 0 < rem.val) (hlt : rem.val < usd.val) (hp : 0 < price.val) (hdec : dec.val ≤ 18)
    (hfit : usd.val * 10^18 ≤ (2^127 - 1) * price.val) (ham : 0 < amount.val) :
    (do let kept_usd ← math.fp.Wad.checked_sub usd env rem
        let w ← math.fp.Wad.div_floor kept_usd env price
        let floor ← math.fp.Wad.to_token_floor w env dec
        let w1 ← math.fp.Wad.from_token env floor dec
        let w2 ← math.fp.Wad.mul_floor w1 env price
        let covered ← core.cmp.PartialOrd.ge.trait_default math.fp.Wad.Insts.CoreCmpPartialOrdWad w2 kept_usd
        let floor1 ← if covered then ok floor else floor + 1#i128
        ok (core.cmp.impls.OrdI128.min floor1 amount)) ⦃ a =>
      0 < a.val ∧ a.val ≤ amount.val ∧
      (a.val = amount.val ∨ (usd.val - rem.val) * 10^18 ≤ a.val * 10^(18 - dec.val) * price.val) ⦄ := by
  unfold math.fp.Wad.checked_sub
  step with checked_sub_nonneg_spec env usd rem hrem.le hlt.le as ⟨k, hk⟩
  have hk0 : 0 < k.val := by linarith
  have hkW : k.val * 10^18 < (2^127 - 1) * price.val := by
    linarith [mul_lt_mul_of_pos_right (show k.val < usd.val by linarith) (by norm_num : (0:Int) < 10^18)]
  step with rp_div_floor_spec env k price hk0.le hp (by nlinarith) as ⟨w, hw⟩
  have hw' := (isFloor_pos hp).mp hw; have hw0 : 0 ≤ w.val := IsFloor.nonneg_of hp hw (by positivity)
  have hwhi : w.val < 2^127 - 1 := by
    by_contra h; linarith [hw'.1, mul_le_mul_of_nonneg_right (not_lt.mp h) hp.le]
  step with rp_to_token_floor_spec env w dec hdec hw0 as ⟨f, hf⟩
  have hS : (0 : Int) < 10^(18 - dec.val) := by positivity
  have hf' := (isFloor_pos hS).mp hf; have hf0 : 0 ≤ f.val := IsFloor.nonneg_of hS hf hw0
  step with from_token_spec env f dec hdec ⟨by nlinarith, by nlinarith⟩ as ⟨w1, hw1⟩
  have hw1p : w1.val * price.val < 2^127 * 10^18 := by
    have := mul_lt_mul_of_pos_right (i128_bounds k).2 (by norm_num : (0:Int) < 10^18)
    linarith [hw'.1, show w1.val * price.val ≤ w.val * price.val by rw [hw1]; exact mul_le_mul_of_nonneg_right hf'.1 hp.le]
  step with rp_mul_floor_spec env w1 price (by rw [hw1]; positivity) hp.le hw1p as ⟨w2, hw2⟩
  simp only [wad_ge, bind_ok]
  by_cases hcov : k.val ≤ w2.val
  · simp only [hcov, decide_true, ↓reduceIte, bind_ok, WP.spec_ok, core.cmp.impls.OrdI128.min_val]
    exact ceil_covered_arith hk hk0 hf0 hw1 ((isFloor_pos (by norm_num)).mp hw2) hcov ham
  · simp only [hcov, decide_false, ↓reduceIte, Bool.false_eq_true]
    step as ⟨f1, hf1⟩; simp only [core.cmp.impls.OrdI128.min_val]
    exact ceil_uncovered_arith hp hk hw' hf' hf0 hf1 ham
theorem rp_huD_ge_of {n d f : Int} (hd : 0 < d) (h : f * d ≤ n) : f ≤ huD n d := by
  obtain ⟨q, hq⟩ := IsHalfUp.exists n d hd; rw [← isHalfUp_eq hd hq]; exact IsHalfUp.ge_of hd hq h
theorem rp_huD_le_of {n d c : Int} (hd : 0 < d) (h : n ≤ c * d) : huD n d ≤ c := by
  obtain ⟨q, hq⟩ := IsHalfUp.exists n d hd; rw [← isHalfUp_eq hd hq]; exact IsHalfUp.le_of hd hq h
theorem rp_huD_mono {n₁ n₂ d : Int} (hd : 0 < d) (h : n₁ ≤ n₂) : huD n₁ d ≤ huD n₂ d := by
  unfold huD; exact Int.ediv_le_ediv (by omega) (by omega)
theorem rp_huD_nonneg {n d : Int} (hd : 0 < d) (h : 0 ≤ n) : 0 ≤ huD n d :=
  Int.ediv_nonneg (by omega) (by omega)
def trimRefunds (e : types.RepayEntry) (r : Std.I128) : List types.PaymentTuple :=
  if r > 0#i128 then [{ asset := e.hub_asset.asset, amount := r }] else []
inductive LegFate (e : types.RepayEntry) : Option types.RepayEntry → List types.PaymentTuple → Prop
  | keep : LegFate e (some e) []
  | trim (a u r : Std.I128) : 0 < a.val → a.val ≤ e.amount.val → 0 ≤ u.val → u.val ≤ e.usd_wad.val →
      r.val = e.amount.val - a.val → LegFate e (some { e with amount := a, usd_wad := u }) (trimRefunds e r)
  | drop (r : Std.I128) : 0 < e.amount.val → r.val = e.amount.val →
      LegFate e none [{ asset := e.hub_asset.asset, amount := r }]
abbrev Fates := List (types.RepayEntry × Option types.RepayEntry × List types.PaymentTuple)
def ExcessShape (L : List types.RepayEntry) (r0 : List types.PaymentTuple) (k : Nat)
    (cur : List types.RepayEntry) (rf : List types.PaymentTuple) : Prop :=
  k ≤ L.length ∧ ∃ F : Fates,
    F.map (·.1) = L.drop k ∧ (∀ f ∈ F, LegFate f.1 f.2.1 f.2.2) ∧
    cur = L.take k ++ F.filterMap (·.2.1) ∧ rf = r0 ++ F.reverse.flatMap (·.2.2)
theorem shape_init (L : List types.RepayEntry) (r0 : List types.PaymentTuple) :
    ExcessShape L r0 L.length L r0 := ⟨le_refl _, [], by simp, by simp, by simp, by simp⟩
theorem shape_cur {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {i : Nat}
    {cur : List types.RepayEntry} {rf : List types.PaymentTuple}
    (h : ExcessShape L r0 (i+1) cur rf) : ∃ e T, L[i]? = some e ∧ cur = L.take i ++ e :: T := by
  obtain ⟨hk, F, -, -, hcur, -⟩ := h
  have hi : i < L.length := by omega
  refine ⟨L[i], F.filterMap (·.2.1), List.getElem?_eq_getElem hi, ?_⟩
  rw [hcur, List.take_succ_eq_append_getElem hi]; simp only [List.append_assoc, List.singleton_append]
theorem shape_step {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {i : Nat}
    {e : types.RepayEntry} {T : List types.RepayEntry} {rf : List types.PaymentTuple}
    {o : Option types.RepayEntry} {rs : List types.PaymentTuple}
    (h : ExcessShape L r0 (i+1) (L.take i ++ e :: T) rf) (he : L[i]? = some e) (hf : LegFate e o rs) :
    ExcessShape L r0 i (L.take i ++ (o.toList ++ T)) (rf ++ rs) := by
  obtain ⟨hk, F, hF, hfate, hcur, hrf⟩ := h
  have hi : i < L.length := by omega
  have hLi : L[i] = e := Option.some.inj ((List.getElem?_eq_getElem hi).symm.trans he)
  have hT : T = F.filterMap (·.2.1) := by
    rw [List.take_succ_eq_append_getElem hi] at hcur
    simpa [List.append_assoc, hLi] using hcur
  refine ⟨by omega, (e, o, rs) :: F, by rw [List.map_cons, hF, List.drop_eq_getElem_cons hi, hLi],
    fun f hfm => ?_, by rw [hT]; cases o <;> simp, by simp [hrf]⟩
  rcases List.mem_cons.mp hfm with rfl | hm <;> [exact hf; exact hfate f hm]
theorem shape_take_len {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {k : Nat}
    {cur : List types.RepayEntry} {rf : List types.PaymentTuple}
    (h : ExcessShape L r0 k cur rf) : (L.take k).length = k := by have := h.1; simp; omega
theorem rp_usdSum_append (P Q : List types.RepayEntry) : usdSum (P ++ Q) = usdSum P + usdSum Q := by
  simp [usdSum]
def ExcessLegOK (keep : Bool) (e : types.RepayEntry) : Prop :=
  0 ≤ e.usd_wad.val ∧
  (0 < e.amount.val → 0 < e.usd_wad.val →
    0 < e.feed.price_wad.val ∧ e.feed.asset_decimals.val ≤ 18 ∧
    e.usd_wad.val * 10^18 ≤ (2^127 - 1) * e.feed.price_wad.val ∧
    e.amount.val * 10^(18 - e.feed.asset_decimals.val) < 2^127 ∧
    tokUsd e.amount.val e.feed.asset_decimals.val e.feed.price_wad.val < 2^127 ∧
    (keep = false →
      e.usd_wad.val ≤ tokUsd e.amount.val e.feed.asset_decimals.val e.feed.price_wad.val))
def ExcessInv (L : List types.RepayEntry) (r0 : List types.PaymentTuple) (E : Int) (keep : Bool)
    (k : Nat) (cur : List types.RepayEntry) (rf : List types.PaymentTuple) (rem : Int) : Prop :=
  ExcessShape L r0 k cur rf ∧ 0 ≤ rem ∧ usdSum cur ≤ usdSum L ∧
  (keep = false → usdSum L - E + rem ≤ usdSum cur) ∧
  (keep = true → usdSum cur ≤ usdSum L - E + rem) ∧
  (0 < rem → ∀ x ∈ cur.drop k, x.amount.val ≤ 0 ∨ x.usd_wad.val = 0)
def ExcessPost (L : List types.RepayEntry) (r0 : List types.PaymentTuple) (E : Int) (keep : Bool)
    (out : List types.RepayEntry × List types.PaymentTuple) : Prop :=
  ∃ k, ExcessShape L r0 k out.1 out.2 ∧ usdSum out.1 ≤ usdSum L ∧
    (keep = false → usdSum L - E ≤ usdSum out.1) ∧
    (keep = true → usdSum out.1 ≤ usdSum L - E ∨
      (k = 0 ∧ ∀ x ∈ out.1, x.amount.val ≤ 0 ∨ x.usd_wad.val = 0))
theorem excess_loop_unfold (env : Env) (cur : List types.RepayEntry) (rf : List types.PaymentTuple)
    (keep : Bool) (rem : math.fp.Wad) (idx : Std.U32) :
    positions.liquidation.math.process_excess_payment_loop env cur rf keep rem idx =
      (do let r ← positions.liquidation.math.process_excess_payment_loop.body env keep cur rf rem idx
          match r with
          | ControlFlow.cont (a, b, c, d) =>
            positions.liquidation.math.process_excess_payment_loop env a b keep c d
          | ControlFlow.done x => ok x) := by
  conv => lhs; unfold positions.liquidation.math.process_excess_payment_loop; rw [loop]
  dsimp only; congr 1; funext r; rcases r with ⟨a, b, c, d⟩ | x <;> rfl
theorem excess_done {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {E : Int}
    {keep : Bool} {k : Nat} {cur : List types.RepayEntry} {rf : List types.PaymentTuple}
    {rem : Int} (h : ExcessInv L r0 E keep k cur rf rem) (hstop : rem ≤ 0 ∨ k = 0) :
    ExcessPost L r0 E keep (cur, rf) := by
  obtain ⟨hsh, hrem0, hle, hnk, hk, hz⟩ := h
  refine ⟨k, hsh, hle, fun h => by linarith [hnk h], fun h => ?_⟩
  rcases hstop with hs | rfl
  · exact Or.inl (by linarith [hk h])
  · by_cases hr : 0 < rem
    · exact Or.inr ⟨rfl, by simpa using hz hr⟩
    · exact Or.inl (by linarith [hk h])
theorem rp_usdSum_cons' (e : types.RepayEntry) (T : List types.RepayEntry) :
    usdSum (e :: T) = e.usd_wad.val + usdSum T := usdSum_cons e T
theorem rp_drop_mid {P T : List types.RepayEntry} {e : types.RepayEntry} {i : Nat}
    (h : P.length = i) : (P ++ e :: T).drop (i + 1) = T := by subst h; simp
theorem rp_drop_mid' {P T : List types.RepayEntry} {i : Nat}
    (h : P.length = i) : (P ++ T).drop i = T := by subst h; simp
theorem trim_refund_step (e : types.RepayEntry) (r : Std.I128) (rf : List types.PaymentTuple) :
    (if r > 0#i128 then ok (rf ++ [{ asset := e.hub_asset.asset, amount := r }], e.hub_asset)
     else ok (rf, e.hub_asset)) = ok (rf ++ trimRefunds e r, e.hub_asset) := by
  unfold trimRefunds; split_ifs <;> simp
theorem inv_skip {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {E : Int} {keep : Bool}
    {i : Nat} {e : types.RepayEntry} {T : List types.RepayEntry} {rf : List types.PaymentTuple}
    {rem : Int} (h : ExcessInv L r0 E keep (i+1) (L.take i ++ e :: T) rf rem)
    (he : L[i]? = some e) (hs : e.amount.val ≤ 0 ∨ e.usd_wad.val = 0) :
    ExcessInv L r0 E keep i (L.take i ++ e :: T) rf rem := by
  obtain ⟨hsh, hrem0, hle, hnk, hk, hz⟩ := h
  have hlen' : (L.take i).length = i := by simp; have := hsh.1; omega
  refine ⟨by simpa using shape_step (o := some e) (rs := []) hsh he LegFate.keep,
    hrem0, hle, hnk, hk, fun hr x hx => ?_⟩
  rw [show L.take i ++ e :: T = L.take i ++ (e :: T) from rfl, rp_drop_mid' hlen'] at hx
  rcases List.mem_cons.mp hx with rfl | hm
  · exact hs
  · exact hz hr x (by rwa [rp_drop_mid hlen'])
theorem inv_partial {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {E : Int}
    {keep : Bool} {i : Nat} {e : types.RepayEntry} {T : List types.RepayEntry}
    {rf : List types.PaymentTuple} {rem : Int} {o : Option types.RepayEntry} {rs : List types.PaymentTuple}
    (h : ExcessInv L r0 E keep (i+1) (L.take i ++ e :: T) rf rem)
    (he : L[i]? = some e) (hf : LegFate e o rs) (hu : usdSum o.toList ≤ e.usd_wad.val)
    (hkeep : keep = true → usdSum o.toList ≤ e.usd_wad.val - rem)
    (hnkeep : keep = false → e.usd_wad.val - rem ≤ usdSum o.toList) :
    ExcessInv L r0 E keep i (L.take i ++ (o.toList ++ T)) (rf ++ rs) 0 := by
  obtain ⟨hsh, hrem0, hle, hnk, hk, _⟩ := h
  refine ⟨shape_step hsh he hf, le_refl _, ?_, ?_, ?_, fun h => absurd h (lt_irrefl _)⟩
  · rw [rp_usdSum_append, rp_usdSum_append] at *; rw [rp_usdSum_cons'] at hle; linarith
  · intro hkf; have := hnk hkf; have := hnkeep hkf
    rw [rp_usdSum_append, rp_usdSum_append] at *; rw [rp_usdSum_cons'] at *; linarith
  · intro hkt; have := hk hkt; have := hkeep hkt
    rw [rp_usdSum_append, rp_usdSum_append] at *; rw [rp_usdSum_cons'] at *; linarith
theorem inv_remove {L : List types.RepayEntry} {r0 : List types.PaymentTuple} {E : Int}
    {keep : Bool} {i : Nat} {e : types.RepayEntry} {T : List types.RepayEntry}
    {rf : List types.PaymentTuple} {rem : Int} {rs : List types.PaymentTuple}
    (h : ExcessInv L r0 E keep (i+1) (L.take i ++ e :: T) rf rem)
    (he : L[i]? = some e) (hf : LegFate e none rs) (hu0 : 0 ≤ e.usd_wad.val) (hur : e.usd_wad.val ≤ rem) :
    ExcessInv L r0 E keep i (L.take i ++ T) (rf ++ rs) (rem - e.usd_wad.val) := by
  obtain ⟨hsh, hrem0, hle, hnk, hk, hz⟩ := h
  have hlen' : (L.take i).length = i := by simp; have := hsh.1; omega
  refine ⟨by simpa using shape_step hsh he hf, by linarith, ?_, ?_, ?_, fun hr x hx => ?_⟩
  · rw [rp_usdSum_append] at *; rw [rp_usdSum_cons'] at hle; linarith
  · intro hkf; have := hnk hkf; rw [rp_usdSum_append] at *; rw [rp_usdSum_cons'] at *; linarith
  · intro hkt; have := hk hkt; rw [rp_usdSum_append] at *; rw [rp_usdSum_cons'] at *; linarith
  · rw [rp_drop_mid' hlen'] at hx; exact hz (by linarith) x (by rwa [rp_drop_mid hlen'])
private theorem partial_trim_usd_spec (env : Env) (e : types.RepayEntry) (a : Std.I128)
    (ha0 : 0 ≤ a.val) (hale : a.val ≤ e.amount.val)
    (hp : 0 < e.feed.price_wad.val) (hdec : e.feed.asset_decimals.val ≤ 18)
    (hfitA : e.amount.val * 10^(18 - e.feed.asset_decimals.val) < 2^127)
    (hfitT : tokUsd e.amount.val e.feed.asset_decimals.val e.feed.price_wad.val < 2^127) :
    (do let w ← math.fp.Wad.from_token env a e.feed.asset_decimals
        math.fp.Wad.mul w env e.feed.price_wad) ⦃ w1 =>
      w1.val = huD (a.val * 10^(18 - e.feed.asset_decimals.val) * e.feed.price_wad.val) (10^18) ∧
      0 ≤ w1.val ⦄ := by
  have hS : (0:Int) < 10^(18 - e.feed.asset_decimals.val) := by positivity
  have haS' := mul_le_mul_of_nonneg_right hale hS.le
  step with from_token_spec env a e.feed.asset_decimals hdec (by constructor <;> nlinarith) as ⟨w, hw⟩
  have hw0 : 0 ≤ w.val := by rw [hw]; positivity
  have htokle : huD (w.val * e.feed.price_wad.val) (10^18) ≤
      tokUsd e.amount.val e.feed.asset_decimals.val e.feed.price_wad.val := by
    rw [hw]; exact rp_huD_mono (by norm_num) (mul_le_mul_of_nonneg_right haS' hp.le)
  step with rp_mul_spec env w e.feed.price_wad hw0 hp.le (by linarith) as ⟨w1, hw1⟩
  exact ⟨by rw [hw1, hw], by rw [hw1]; exact rp_huD_nonneg (by norm_num) (by positivity)⟩
theorem excess_loop_spec (env : Env) (L : List types.RepayEntry) (r0 : List types.PaymentTuple)
    (E : Int) (keep : Bool) (hok : ∀ e ∈ L, ExcessLegOK keep e) :
    ∀ (k : Nat) (cur : List types.RepayEntry) (rf : List types.PaymentTuple) (rem : math.fp.Wad)
      (idx : Std.U32), idx.val = k → ExcessInv L r0 E keep k cur rf rem.val →
      positions.liquidation.math.process_excess_payment_loop env cur rf keep rem idx
        ⦃ out => ExcessPost L r0 E keep out ⦄
  | 0, cur, rf, rem, idx, hidx, hinv => by
    rw [excess_loop_unfold]
    have hidx0 : ¬ (idx > 0#u32) := by simp [UScalar.lt_equiv]; omega
    simp only [positions.liquidation.math.process_excess_payment_loop.body, wad_gt, rp_zero_val,
      hidx0, ↓reduceIte, bind_ok]
    split <;> simp only [bind_ok, WP.spec_ok] <;> exact excess_done hinv (Or.inr rfl)
  | i + 1, cur, rf, rem, idx, hidx, hinv => by
    have hinv0 := hinv; obtain ⟨hsh, hrem0, hle, hnk, hk, hz⟩ := hinv
    obtain ⟨e, T, he, rfl⟩ := shape_cur hsh
    have hiL : i < L.length := by have := hsh.1; omega
    have hlen : (L.take i).length = i := by simp; omega
    obtain ⟨husd0, hpart⟩ := hok e (List.mem_of_getElem? he)
    rw [excess_loop_unfold]
    simp only [positions.liquidation.math.process_excess_payment_loop.body, wad_gt, rp_zero_val]
    by_cases hr : 0 < rem.val
    swap
    · simp only [hr, decide_false, Bool.false_eq_true, ↓reduceIte, bind_ok, WP.spec_ok]
      exact excess_done hinv0 (Or.inl (by linarith))
    have hidx0 : idx > 0#u32 := by simp [UScalar.lt_equiv]; omega
    simp only [hr, decide_true, ↓reduceIte, hidx0, bind_ok]
    step as ⟨idx1, hidx1⟩
    have hi1 : idx1.val = i := by omega
    have hget : controller_soroban_sdk_aeneas_shim.Vec.get (L.take i ++ e :: T) idx1 = ok (some e) := by
      simp only [controller_soroban_sdk_aeneas_shim.Vec.get, SorobanLeanAeneas.SdkModels.Vec.get, hi1]; rw [← hlen]; simp
    have hrm : controller_soroban_sdk_aeneas_shim.Vec.remove (L.take i ++ e :: T) idx1 = ok (some (), L.take i ++ T) := by
      simp only [controller_soroban_sdk_aeneas_shim.Vec.remove, SorobanLeanAeneas.SdkModels.Vec.remove, hi1]
      rw [List.eraseIdx_append_of_length_le (by omega)]; simp [hlen]
    have hset : ∀ x, controller_soroban_sdk_aeneas_shim.Vec.set (L.take i ++ e :: T) idx1 x = ok (L.take i ++ x :: T) := fun x => by
      simp only [controller_soroban_sdk_aeneas_shim.Vec.set, SorobanLeanAeneas.SdkModels.Vec.set, hi1]; rw [List.set_append_right _ _ (by omega)]; simp [hlen]
    simp only [hget, bind_ok, validation.expect_invariant, core.option.Option.unwrap_or_else, wad_from_same]
    by_cases ham : e.amount.val ≤ 0
    · simp only [show e.amount ≤ 0#i128 by simp [IScalar.le_equiv]; omega, ↓reduceIte, bind_ok]
      exact excess_loop_spec env L r0 E keep hok i _ rf rem idx1 hi1 (inv_skip hinv0 he (Or.inl ham))
    simp only [show ¬ (e.amount ≤ 0#i128) by simp [IScalar.le_equiv]; omega, ↓reduceIte,
      math.fp.Wad.Insts.CoreCmpPartialEqWad.eq, bind_ok]
    by_cases hu0 : e.usd_wad.val = 0
    · simp only [show e.usd_wad = math.fp.Wad.ZERO from IScalar.eq_of_val_eq (by rw [hu0, rp_zero_val]),
        decide_true, ↓reduceIte, bind_ok]
      exact excess_loop_spec env L r0 E keep hok i _ rf rem idx1 hi1 (inv_skip hinv0 he (Or.inr hu0))
    simp only [show ¬ (e.usd_wad = math.fp.Wad.ZERO) from fun h => hu0 (by rw [h, rp_zero_val]),
      decide_false, Bool.false_eq_true, ↓reduceIte]
    have hamp : 0 < e.amount.val := by omega
    obtain ⟨hp, hdec, hfitU, hfitA, hfitT, hback⟩ := hpart hamp (lt_of_le_of_ne husd0 (Ne.symm hu0))
    have hS : (0:Int) < 10^(18 - e.feed.asset_decimals.val) := by positivity
    by_cases hlt : rem.val < e.usd_wad.val
    swap
    · simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte, bind_ok,
        controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, hrm]
      unfold math.fp.Wad.checked_sub
      step with checked_sub_nonneg_spec env rem e.usd_wad husd0 (by linarith) as ⟨r', hr'⟩
      have hi := inv_remove hinv0 he (LegFate.drop e.amount hamp rfl) husd0 (by linarith)
      rw [← hr'] at hi; exact excess_loop_spec env L r0 E keep hok i _ _ r' idx1 hi1 hi
    simp only [hlt, decide_true, ↓reduceIte]
    cases keep with
    | true =>
      simp only [↓reduceIte]; unfold math.fp.Wad.checked_sub
      step with checked_sub_nonneg_spec env e.usd_wad rem hrem0 hlt.le as ⟨kw, hkw⟩
      have hkw0 : 0 ≤ kw.val := by linarith
      step with rp_div_floor_spec env kw e.feed.price_wad hkw0 hp (by rw [hkw]; nlinarith) as ⟨w0, hw0f⟩
      have hw0nn : 0 ≤ w0.val := IsFloor.nonneg_of hp hw0f (by positivity)
      step with rp_to_token_floor_spec env w0 e.feed.asset_decimals hdec hw0nn as ⟨fi, hfi⟩
      obtain ⟨ha0, hale, haS⟩ := keep_amount_arith hS hp hkw hw0f hfi hw0nn hamp
      rw [← core.cmp.impls.OrdI128.min_val] at ha0 hale haS
      generalize core.cmp.impls.OrdI128.min fi e.amount = a at ha0 hale haS ⊢
      rw [← Std.bind_assoc]
      apply WP.spec_bind (partial_trim_usd_spec env e a ha0 hale hp hdec hfitA hfitT)
      rintro w1 ⟨hw1, hw10⟩
      have hw1le : w1.val ≤ e.usd_wad.val - rem.val := by
        rw [hw1]; exact rp_huD_le_of (by norm_num) (by linarith [haS])
      simp only [wad_min, show ¬ (e.usd_wad.val < w1.val) by linarith, ↓reduceIte, bind_ok,
        controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back,
        math.fp.Wad.raw]
      step as ⟨r, hr⟩
      simp only [trim_refund_step, bind_ok]
      by_cases ha00 : a = 0#i128
      · have haz : a.val = 0 := by rw [ha00]; rfl
        simp only [ha00, ↓reduceIte, hrm, bind_ok]
        step with checked_sub_nonneg_spec env e.usd_wad w1 hw10 (by linarith) as ⟨rm, hrm'⟩
        simp only [wad_ge, show rem.val ≤ rm.val by linarith, decide_true, ↓reduceIte, bind_ok]
        have hi := inv_partial (o := none) hinv0 he (LegFate.drop r hamp (by rw [hr, haz]; ring))
          (by simp [usdSum]; linarith) (fun _ => by simp [usdSum]; linarith) (by intro h; cases h)
        simp only [Option.toList_none, List.nil_append, ← rp_zero_val] at hi
        have hrpos : r > 0#i128 := by simp [IScalar.lt_equiv, hr, haz, hamp]
        simp only [trimRefunds, hrpos, ↓reduceIte] at *
        exact excess_loop_spec env L r0 E true hok i _ _ _ idx1 hi1 hi
      · have ha0' : 0 < a.val := by
          have : a.val ≠ 0 := fun h => ha00 (IScalar.eq_of_val_eq h); omega
        simp only [ha00, ↓reduceIte, hset, bind_ok]
        step with checked_sub_nonneg_spec env e.usd_wad w1 hw10 (by linarith) as ⟨rm, hrm'⟩
        simp only [wad_ge, show rem.val ≤ rm.val by linarith, decide_true, ↓reduceIte, bind_ok]
        have hi := inv_partial hinv0 he (LegFate.trim a w1 r ha0' hale hw10 (by linarith) hr)
          (by simp [usdSum]; linarith) (fun _ => by simp [usdSum]; linarith) (by intro h; cases h)
        simp only [Option.toList_some, List.singleton_append, ← rp_zero_val] at hi
        exact excess_loop_spec env L r0 E true hok i _ _ _ idx1 hi1 hi
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte]; unfold math.fp.Wad.checked_sub
      step with checked_sub_nonneg_spec env e.usd_wad rem hrem0 hlt.le as ⟨kw, hkw⟩
      have hk0 : 0 < kw.val := by linarith
      have hkW : kw.val * 10^18 < (2^127 - 1) * e.feed.price_wad.val := by
        linarith [mul_lt_mul_of_pos_right (show kw.val < e.usd_wad.val by linarith) (by norm_num : (0:Int) < 10^18)]
      step with rp_div_floor_spec env kw e.feed.price_wad hk0.le hp (by nlinarith) as ⟨w0, hw0f⟩
      have hw' := (isFloor_pos hp).mp hw0f
      have hw0nn : 0 ≤ w0.val := IsFloor.nonneg_of hp hw0f (by positivity)
      have hwhi : w0.val < 2^127 - 1 := by
        by_contra h; linarith [hw'.1, mul_le_mul_of_nonneg_right (not_lt.mp h) hp.le]
      step with rp_to_token_floor_spec env w0 e.feed.asset_decimals hdec hw0nn as ⟨f, hf⟩
      have hf' := (isFloor_pos hS).mp hf
      have hf0 : 0 ≤ f.val := IsFloor.nonneg_of hS hf hw0nn
      step with from_token_spec env f e.feed.asset_decimals hdec (by constructor <;> nlinarith) as ⟨v1, hv1⟩
      have hv1p : v1.val * e.feed.price_wad.val < 2^127 * 10^18 := by
        have hkb := i128_bounds kw
        have : v1.val * e.feed.price_wad.val ≤ w0.val * e.feed.price_wad.val := by
          rw [hv1]; exact mul_le_mul_of_nonneg_right hf'.1 hp.le
        linarith [hw'.1, mul_lt_mul_of_pos_right hkb.2 (by norm_num : (0:Int) < 10^18)]
      step with rp_mul_floor_spec env v1 e.feed.price_wad (by rw [hv1]; positivity) hp.le hv1p as ⟨v2, hv2⟩
      have hv2' := (isFloor_pos (by norm_num : (0:Int) < 10^18)).mp hv2
      have hfw : f.val ≤ w0.val := by nlinarith
      simp only [wad_ge]
      by_cases hcv : kw.val ≤ v2.val
      on_goal 1 =>
        simp only [hcv, decide_true, ↓reduceIte, bind_ok]
        obtain ⟨ha1, hale, hcov⟩ := ceil_covered_arith hkw hk0 hf0 hv1 hv2' hcv hamp
        rw [← core.cmp.impls.OrdI128.min_val] at ha1 hale hcov
        generalize core.cmp.impls.OrdI128.min f e.amount = a at ha1 hale hcov ⊢
      on_goal 2 =>
        simp only [hcv, decide_false, Bool.false_eq_true, ↓reduceIte, bind_ok]
        step as ⟨f1, hf1⟩
        obtain ⟨ha1, hale, hcov⟩ := ceil_uncovered_arith hp hkw hw' hf' hf0 hf1 hamp
        rw [← core.cmp.impls.OrdI128.min_val] at ha1 hale hcov
        generalize core.cmp.impls.OrdI128.min f1 e.amount = a at ha1 hale hcov ⊢
      all_goals
        rw [← Std.bind_assoc]
        apply WP.spec_bind (partial_trim_usd_spec env e a ha1.le hale hp hdec hfitA hfitT)
        rintro w1 ⟨hw1, hw10⟩
        have hw1ge : e.usd_wad.val - rem.val ≤ w1.val := by
          rcases hcov with heq | hcv'
          · have := hback rfl; rw [hw1, heq]; unfold tokUsd at this; linarith
          · rw [hw1]; exact rp_huD_ge_of (by norm_num) hcv'
        have ha00 : ¬ (a = 0#i128) := fun h => by rw [h] at ha1; simp at ha1
        simp only [wad_min, bind_ok, controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
          controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, math.fp.Wad.raw]
        generalize hu : (if e.usd_wad.val < w1.val then e.usd_wad else w1) = u
        have hu0' : 0 ≤ u.val := by rw [← hu]; split <;> linarith
        have hule' : u.val ≤ e.usd_wad.val := by rw [← hu]; split <;> linarith
        have huge' : e.usd_wad.val - rem.val ≤ u.val := by rw [← hu]; split <;> linarith
        step as ⟨r, hr⟩
        simp only [trim_refund_step, bind_ok, ha00, ↓reduceIte, hset]
        have hi := inv_partial hinv0 he (LegFate.trim a u r ha1 hale hu0' hule' hr)
          (by simp [usdSum, hule']) (by intro h; cases h) (fun _ => by simp [usdSum]; linarith)
        simp only [Option.toList_some, List.singleton_append, ← rp_zero_val] at hi
        simpa using excess_loop_spec env L r0 E false hok i _ _ _ idx1 hi1 hi
theorem process_excess_payment_spec (env : Env) (L : List types.RepayEntry)
    (r0 : List types.PaymentTuple) (E : math.fp.Wad) (keep : Bool)
    (hlen : L.length < 2^32) (hE : 0 ≤ E.val) (hok : ∀ e ∈ L, ExcessLegOK keep e) :
    positions.liquidation.math.process_excess_payment env L r0 E keep ⦃ out => ExcessPost L r0 E.val keep out ⦄ := by
  unfold positions.liquidation.math.process_excess_payment
  simp only [controller_soroban_sdk_aeneas_shim.Vec.len, SorobanLeanAeneas.SdkModels.Vec.len, UScalar.tryMk]
  have hk := UScalar.tryMkOpt_eq .U32 L.length
  cases hko : UScalar.tryMkOpt .U32 L.length with
  | none => exfalso; rw [hko] at hk; apply hk; simp [UScalar.inBounds, UScalarTy.numBits]; omega
  | some n =>
    rw [hko] at hk; simp only [Result.ofOption, bind_ok]
    exact excess_loop_spec env L r0 E.val keep hok L.length L r0 E n hk.1
      ⟨shape_init L r0, hE, le_refl _, fun _ => by linarith, fun _ => by linarith, fun _ x hx => by simp at hx⟩
def amtSum (l : List types.RepayEntry) : Int := (l.map (fun e => e.amount.val)).sum
def refSum (l : List types.PaymentTuple) : Int := (l.map (fun r => r.amount.val)).sum
theorem legFate_amount {e : types.RepayEntry} {o : Option types.RepayEntry}
    {rs : List types.PaymentTuple} (h : LegFate e o rs) : amtSum o.toList + refSum rs = e.amount.val := by
  cases h with
  | keep => simp [amtSum, refSum]
  | trim a u r _ hle _ _ hr =>
    by_cases hpos : r > 0#i128
    · simp [amtSum, refSum, trimRefunds, hpos, hr]
    · have : ¬ 0 < r.val := by simpa [IScalar.lt_equiv] using hpos
      simp [amtSum, refSum, trimRefunds, hpos]; omega
  | drop r _ hr => simp [amtSum, refSum, hr]
theorem fates_amount (F : Fates) (h : ∀ f ∈ F, LegFate f.1 f.2.1 f.2.2) :
    amtSum (F.filterMap (·.2.1)) + refSum (F.reverse.flatMap (·.2.2)) = amtSum (F.map (·.1)) := by
  induction F with
  | nil => simp [amtSum, refSum]
  | cons f F ih =>
    obtain ⟨e, o, rs⟩ := f
    have h1 := legFate_amount (h (e, o, rs) (by simp))
    have h2 := ih fun x hx => h x (by simp [hx])
    rw [show (((e, o, rs) :: F).filterMap (·.2.1)) = o.toList ++ F.filterMap (·.2.1) by cases o <;> simp]
    simp [amtSum, refSum] at h1 h2 ⊢; linarith
theorem excess_tokens_conserved {L : List types.RepayEntry} {r0 : List types.PaymentTuple}
    {k : Nat} {out : List types.RepayEntry} {rf : List types.PaymentTuple} (h : ExcessShape L r0 k out rf) :
    ∃ new, rf = r0 ++ new ∧ amtSum out + refSum new = amtSum L := by
  obtain ⟨hk, F, hF, hfate, hout, hrf⟩ := h
  have hfa := fates_amount F hfate; rw [hF] at hfa
  have hL : amtSum L = amtSum (L.take k) + amtSum (L.drop k) := by
    (conv => lhs; rw [← List.take_append_drop k L]); simp [amtSum]
  refine ⟨_, hrf, ?_⟩
  rw [hout, hL]; simp only [amtSum, List.map_append, List.sum_append] at hfa ⊢; linarith
theorem excess_length_le {L : List types.RepayEntry} {r0 : List types.PaymentTuple}
    {k : Nat} {out : List types.RepayEntry} {rf : List types.PaymentTuple}
    (h : ExcessShape L r0 k out rf) : out.length ≤ L.length := by
  obtain ⟨hk, F, hF, -, hout, -⟩ := h
  have h1 := List.length_filterMap_le (·.2.1) F
  have h2 : F.length = (L.drop k).length := by rw [← hF, List.length_map]
  rw [hout, List.length_append]; simp only [List.length_drop, List.length_take] at h2 ⊢; omega
theorem legFate_removed_iff {e : types.RepayEntry} {o : Option types.RepayEntry}
    {rs : List types.PaymentTuple} (h : LegFate e o rs) : (o = none ↔ ∃ r, rs = [r] ∧ r.amount.val = e.amount.val) ∧
    (∀ x, o = some x → ∀ r ∈ rs, r.amount.val < e.amount.val) := by
  cases h with
  | keep => simp
  | trim a u r ha _ _ _ hr =>
    by_cases hpos : r > 0#i128
    · simp [trimRefunds, hpos]; omega
    · simp [trimRefunds, hpos]
  | drop r _ hr => simp [hr]
theorem excess_nonneg {L : List types.RepayEntry} {r0 : List types.PaymentTuple}
    {k : Nat} {out : List types.RepayEntry} {rf : List types.PaymentTuple}
    (h : ExcessShape L r0 k out rf) (hL : ∀ e ∈ L, 0 ≤ e.amount.val ∧ 0 ≤ e.usd_wad.val) :
    (∀ x ∈ out, 0 ≤ x.amount.val ∧ 0 ≤ x.usd_wad.val) ∧ ∃ new, rf = r0 ++ new ∧ ∀ r ∈ new, 0 ≤ r.amount.val := by
  obtain ⟨hk, F, hF, hfate, hout, hrf⟩ := h
  have hmemF : ∀ f ∈ F, f.1 ∈ L := fun f hf =>
    List.mem_of_mem_drop (by rw [← hF]; exact List.mem_map_of_mem hf)
  refine ⟨fun x hx => ?_, _, hrf, fun r hr => ?_⟩
  · rw [hout] at hx
    rcases List.mem_append.mp hx with hx | hx
    · exact hL x (List.mem_of_mem_take hx)
    · obtain ⟨⟨e, o, rs⟩, hf, hfx⟩ := List.mem_filterMap.mp hx
      have he := hL e (hmemF _ hf); have hft := hfate _ hf; simp only at hfx hft he
      cases hft with
      | keep => simp at hfx; subst hfx; exact he
      | trim a u r ha _ hu _ _ => simp at hfx; subst hfx; exact ⟨ha.le, hu⟩
      | drop => simp at hfx
  · obtain ⟨⟨e, o, rs⟩, hf, hrs⟩ := List.mem_flatMap.mp hr
    have he := hL e (hmemF _ (List.mem_reverse.mp hf))
    have hft := hfate _ (List.mem_reverse.mp hf); simp only at hrs hft he
    cases hft with
    | keep => simp at hrs
    | trim a u r' _ hae _ _ hr' =>
      by_cases hpos : r' > 0#i128 <;> simp [trimRefunds, hpos] at hrs
      subst hrs; simp; omega
    | drop r' _ hr' => simp at hrs; subst hrs; simp; omega
def LegLe (e x : types.RepayEntry) : Prop :=
  x = e ∨ ∃ a u : Std.I128, x = { e with amount := a, usd_wad := u } ∧ 0 < a.val ∧
    a.val ≤ e.amount.val ∧ 0 ≤ u.val ∧ u.val ≤ e.usd_wad.val
theorem LegLe.hub_asset {e x : types.RepayEntry} (h : LegLe e x) : x.hub_asset = e.hub_asset := by
  rcases h with rfl | ⟨_, _, rfl, -⟩ <;> rfl
theorem LegLe.amount_le {e x : types.RepayEntry} (h : LegLe e x) : x.amount.val ≤ e.amount.val := by
  rcases h with rfl | ⟨_, _, rfl, _, h, -⟩ <;> [exact le_refl _; exact h]
theorem LegLe.usd_le {e x : types.RepayEntry} (h : LegLe e x) : x.usd_wad.val ≤ e.usd_wad.val := by
  rcases h with rfl | ⟨_, _, rfl, _, _, _, h⟩ <;> [exact le_refl _; exact h]
theorem excess_sublist {L : List types.RepayEntry} {r0 : List types.PaymentTuple}
    {k : Nat} {out : List types.RepayEntry} {rf : List types.PaymentTuple} (h : ExcessShape L r0 k out rf) :
    ∃ S, S.Sublist L ∧ List.Forall₂ LegLe S out := by
  obtain ⟨hk, F, hF, hfate, hout, -⟩ := h
  have key : ∀ F : Fates, (∀ f ∈ F, LegFate f.1 f.2.1 f.2.2) →
      ∃ S, S.Sublist (F.map (·.1)) ∧ List.Forall₂ LegLe S (F.filterMap (·.2.1)) := by
    intro F; induction F with
    | nil => intro _; exact ⟨[], .slnil, .nil⟩
    | cons f F ih =>
      intro hf; obtain ⟨e, o, rs⟩ := f
      obtain ⟨S, hS, h2⟩ := ih fun x hx => hf x (by simp [hx])
      have hft := hf (e, o, rs) (by simp); simp only at hft
      cases hft with
      | keep => exact ⟨e :: S, hS.cons_cons e, by simpa using List.Forall₂.cons (R := LegLe) (Or.inl rfl) h2⟩
      | trim a u r ha hae hu hue _ =>
        exact ⟨e :: S, hS.cons_cons e, by simpa using List.Forall₂.cons (R := LegLe) (Or.inr ⟨a, u, rfl, ha, hae, hu, hue⟩) h2⟩
      | drop => exact ⟨S, hS.cons e, by simpa using h2⟩
  obtain ⟨S, hS, h2⟩ := key F hfate
  refine ⟨L.take k ++ S, ?_, ?_⟩
  · conv => rhs; rw [← List.take_append_drop k L]
    rw [hF] at hS; exact (List.Sublist.refl _).append hS
  · rw [hout]; exact List.rel_append (List.forall₂_same.mpr fun _ _ => (Or.inl rfl : LegLe _ _)) h2
end ControllerAeneas.Proofs
