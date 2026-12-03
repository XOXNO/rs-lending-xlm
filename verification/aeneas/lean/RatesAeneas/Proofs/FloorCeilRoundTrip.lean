/-
Round trips of the share conversions (ADR-0003, "Indexed shares and directed
rounding"), stated about the composed production calls:

* deposit then claim never pays out more than was deposited:
  `unscale_supply_floor(calculate_scaled_supply(a)) ≤ a`;
* borrow then repay never owes less than was borrowed:
  `unscale_borrow_ceil(calculate_scaled_borrow(a)) ≥ a`.

Both hold at every positive index, using the same index on both legs. If
one raw share is worth at most one base unit, each round trip differs from
the input by at most one base unit.
-/
import RatesAeneas.Proofs.FloorCeilScaling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

/-- Every `n` has a floor by a nonzero `d` (the truncation candidate). -/
theorem exists_isFloor (n d : Int) (hd : d ≠ 0) : ∃ q, IsFloor n d q :=
  ⟨_, truncFloor_isFloor n d hd (decide (¬ d ∣ n)) (by simp)⟩

/-- Every `n` has a ceiling by a nonzero `d`. -/
theorem exists_isCeil (n d : Int) (hd : d ≠ 0) : ∃ q, IsCeil n d q :=
  ⟨_, truncCeil_isCeil n d hd (decide (¬ d ∣ n)) (by simp)⟩

/-- **Deposit then claim never pays out more (ADR-0003).** Supplying
`amount ≥ 0` asset units at a positive supply index mints
`s = calculate_scaled_supply(amount)` shares; claiming those shares back at the
same index with `unscale_supply_floor` returns at most `amount`. The composed
calls return. The shortfall is at most one base unit when one raw share is
worth at most one base unit.

Hypotheses: `decimals < 27` (listed assets have at most
`MAX_ASSET_DECIMALS = 18`); `0 < index` (supply index ≥
`SUPPLY_INDEX_FLOOR_RAW = RAY/1000`, INV-IDX-02); `amount ≥ 0` (entry paths
reject non-positive amounts); `A = amount*10^(27-decimals)` and the minted
share count fit `i128` (otherwise the supply aborts). No fit hypothesis is
needed for the claim leg: it is derived. -/
theorem supply_round_trip
    (env : Env) (amount : Std.I128) (dec : Std.U32) (index : Std.I128)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hamt : 0 ≤ amount.val)
    (hA : amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    (do
      let s ← rates.scaling.calculate_scaled_supply env amount dec index
      rates.scaling.unscale_supply_floor env s index dec) ⦃ r =>
        r.val ≤ amount.val ∧
        (index.val ≤ 10^27 * 10^(27 - dec.val) → amount.val ≤ r.val + 1) ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
  step with calculate_scaled_supply_spec env amount dec index hdec hidx ⟨by omega, hA⟩ hfit
    as ⟨s, hs⟩
  generalize hAdef : amount.val * 10^(27 - dec.val) = A at hs hA hA0
  unfold IsFloor at hs; rw [ite_eq_left hidx] at hs
  obtain ⟨hs1, hs2⟩ := hs
  -- the minted shares are non-negative
  have hs0 : 0 ≤ s.val := by
    by_contra h
    have : (s.val + 1) * index.val ≤ 0 := by nlinarith
    nlinarith
  have hsi : 0 ≤ s.val * index.val := by positivity
  -- the intermediate floor fits
  obtain ⟨m, hm⟩ := exists_isFloor (s.val * index.val) (10^27) (by norm_num)
  have hmb : -2^127 ≤ m ∧ m < 2^127 := by
    have hm' := hm
    unfold IsFloor at hm'; rw [ite_eq_left (by norm_num)] at hm'
    constructor
    · by_contra h
      have : (m + 1) * 10^27 ≤ 0 := by nlinarith
      omega
    · by_contra h
      have : A * 10^27 < m * 10^27 := by nlinarith
      have : A < m := lt_of_mul_lt_mul_right this (by norm_num)
      omega
  apply WP.spec_mono (unscale_supply_floor_spec env s index dec (by omega) hsi
    ⟨m, hm, hmb.1, hmb.2⟩)
  intro r hr
  unfold IsFloor at hr; rw [ite_eq_left (by positivity)] at hr
  rw [← hAdef] at hs1 hs2
  constructor
  · have h1 : r.val * (10^27 * 10^(27 - dec.val)) ≤
        amount.val * (10^27 * 10^(27 - dec.val)) := by
      nlinarith [hr.1]
    exact le_of_mul_le_mul_right h1 (by positivity)
  · intro shareBound
    have h1 : amount.val * (10^27 * 10^(27 - dec.val)) <
        (r.val + 2) * (10^27 * 10^(27 - dec.val)) := by
      nlinarith [hr.2]
    have bound := lt_of_mul_lt_mul_right h1 (by positivity)
    omega

/-- **Borrow then repay never owes less (ADR-0003).** Borrowing `amount ≥ 0`
asset units at a positive borrow index mints
`s = calculate_scaled_borrow(amount)` (ceiling) debt shares; valuing that debt
at the same index with `unscale_borrow_ceil` gives at least `amount`. The
composed calls return. The excess is at most one base unit when one raw share
is worth at most one base unit.

Hypotheses: `decimals < 27`; `0 < index` (borrow index ≥ RAY, INV-IDX-01);
`amount ≥ 0`; the debt share count fits `i128`; and
`(A + 1) * RAY + index ≤ 2^127 * RAY` with `A = amount*10^(27-decimals)`,
which bounds the intermediate `⌈s*index/RAY⌉` (≤ `A + index/RAY + 1`) inside
`i128`. Production: `index ≤ MAX_BORROW_INDEX_RAY = 10^36`, so this only asks
`A + 10^9 + 1 ≤ 2^127`. -/
theorem borrow_round_trip
    (env : Env) (amount : Std.I128) (dec : Std.U32) (index : Std.I128)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hamt : 0 ≤ amount.val)
    (hA : (amount.val * 10^(27 - dec.val) + 1) * 10^27 + index.val ≤ 2^127 * 10^27)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    (do
      let s ← rates.scaling.calculate_scaled_borrow env amount dec index
      rates.scaling.unscale_borrow_ceil env s index dec) ⦃ r =>
        amount.val ≤ r.val ∧
        (index.val ≤ 10^27 * 10^(27 - dec.val) → r.val ≤ amount.val + 1) ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
  have hAlt : amount.val * 10^(27 - dec.val) < 2^127 := by
    by_contra h
    have : (2:Int)^127 * 10^27 + 10^27 ≤ (amount.val * 10^(27 - dec.val) + 1) * 10^27 := by
      nlinarith
    omega
  step with calculate_scaled_borrow_spec env amount dec index hdec (by omega) ⟨by omega, hAlt⟩ hfit
    as ⟨s, hs⟩
  generalize hAdef : amount.val * 10^(27 - dec.val) = A at hs hA hA0 hAlt
  unfold IsCeil at hs; rw [ite_eq_left hidx] at hs
  obtain ⟨hs1, hs2⟩ := hs
  obtain ⟨m, hm⟩ := exists_isCeil (s.val * index.val) (10^27) (by norm_num)
  have hmb : -2^127 ≤ m ∧ m < 2^127 := by
    have hm' := hm
    unfold IsCeil at hm'; rw [ite_eq_left (by norm_num)] at hm'
    constructor
    · by_contra h
      have : m * 10^27 < 0 := by nlinarith
      nlinarith
    · by_contra h
      have : (2:Int)^127 * 10^27 ≤ m * 10^27 := by nlinarith
      omega
  apply WP.spec_mono (unscale_borrow_ceil_spec env s index dec (by omega) ⟨m, hm, hmb.1, hmb.2⟩)
  intro r hr
  unfold IsCeil at hr; rw [ite_eq_left (by positivity)] at hr
  rw [← hAdef] at hs1 hs2
  constructor
  · have h1 : amount.val * (10^27 * 10^(27 - dec.val)) ≤
        r.val * (10^27 * 10^(27 - dec.val)) := by
      nlinarith [hr.1]
    exact le_of_mul_le_mul_right h1 (by positivity)
  · intro shareBound
    have h1 : r.val * (10^27 * 10^(27 - dec.val)) <
        (amount.val + 2) * (10^27 * 10^(27 - dec.val)) := by
      nlinarith [hr.2]
    have bound := lt_of_mul_lt_mul_right h1 (by positivity)
    omega

end RatesAeneas.Proofs
