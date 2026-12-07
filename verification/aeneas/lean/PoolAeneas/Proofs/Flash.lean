/-
Flash-loan arithmetic of `contracts/pool/src/ops/flash.rs`: the fee and the
expected balances `terms` computes (INV-FLASH-01).

The token calls and the receiver callback are outside the model; the theorem
is about the numbers the balance checks compare against.
-/
import PoolAeneas.Proofs.Interest
import PoolAeneas.Proofs.Cash
import PoolAeneas.Proofs.RatesHalfUpWrappers

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

/-- The half-up quotient exists (`Int.ediv` of `2n + d` by `2d`). -/
theorem isHalfUp_exists (n d : Int) (hd : 0 < d) : ∃ q, IsHalfUp n d q :=
  IsHalfUp.exists n d hd

/-- `BPS` is 10000. -/
theorem bps_const_val : (constants.shared.BPS).val = 10000 :=
  bps_val

/-- `Bps::flash_loan_fee_on(amount)` for `0 ≤ bps ≤ 10000` and `amount ≥ 0`:
`amount * bps / 10000` rounded half up, or 1 when the rate is positive and
that rounds to zero. Never aborts. -/
theorem flash_loan_fee_on_spec (env : Env) (k amount : Std.I128)
    (hk0 : 0 ≤ k.val) (hk : k.val ≤ 10000) (hamt : 0 ≤ amount.val) :
    math.fp.Bps.flash_loan_fee_on k env amount ⦃ f => ∃ h : Int,
      IsHalfUp (amount.val * k.val) 10000 h ∧ 0 ≤ h ∧ h ≤ amount.val ∧
      f.val = (if 0 < k.val ∧ h = 0 then 1 else h) ⦄ := by
  unfold math.fp.Bps.flash_loan_fee_on math.fp.Bps.raw
  step with RatesProofs.bps_apply_to_spec env k amount ⟨hk0, hk⟩ hamt as ⟨f, hf, hh0, hhle⟩
  by_cases hkp : k > 0#i128
  · have hkp' : 0 < k.val := by simpa [IScalar.lt_equiv] using hkp
    simp only [hkp, ↓reduceIte]
    by_cases hf0 : f = 0#i128
    · simp only [hf0, ↓reduceIte, WP.spec_ok]
      exact ⟨f.val, hf, hh0, hhle, by simp [hkp', show f.val = 0 by simp [hf0]]⟩
    · have hne : f.val ≠ 0 := fun h0 => hf0 (IScalar.eq_of_val_eq (by simpa using h0))
      simp only [hf0, ↓reduceIte, WP.spec_ok]
      exact ⟨f.val, hf, hh0, hhle, by simp [hne]⟩
  · have hkp' : ¬ 0 < k.val := by simpa [IScalar.lt_equiv] using hkp
    simp only [hkp, ↓reduceIte, WP.spec_ok]
    exact ⟨f.val, hf, hh0, hhle, by simp [hkp']⟩

/-- **Flash-loan terms are exact (INV-FLASH-01).** For principal `P > 0`,
fee rate `bps ≤ 10000` and pre-loan pool balance `B ≥ P` with `B + P` fitting
`i128`, `terms` returns (never aborts) with

* fee `F = h`, where `h` is `P * bps / 10000` rounded half up, except that a
  positive rate that rounds to zero charges `F = 1` (`flash_loan_fee_on`);
  `0 ≤ F ≤ P`, and `F > 0` whenever `bps > 0`;
* `total_repayment = P + F`;
* `balance_after_payout = B - P` and `balance_after_repayment = B + F`, so
  the post-repayment balance is the post-payout balance plus exactly the
  amount pulled: `(B - P) + (P + F) = B + F`.

Hypotheses: `P > 0` (`prepare` calls `require_positive_amount`); `bps ≤ 10000`
(market params enforce `flashloan_fee ≤ MAX_FLASHLOAN_FEE_BPS = 500`);
`P ≤ B`: the principal is paid out of the pool's balance `B`, so the
payout transfer fails otherwise; `B + P < 2^127` (token supplies are far
below). -/
theorem terms_spec (env : Env) (amount : Std.I128) (fee_bps : Std.U32) (pre : Std.I128)
    (hamt : 0 < amount.val) (hbps : fee_bps.val ≤ 10000) (hpre : amount.val ≤ pre.val)
    (hfit : pre.val + amount.val < 2^127) :
    ops.flash.terms env amount fee_bps pre ⦃ t =>
      ∃ h : Int, IsHalfUp (amount.val * fee_bps.val) 10000 h ∧
        t.fee.val = (if 0 < fee_bps.val ∧ h = 0 then 1 else h) ∧
        0 ≤ t.fee.val ∧ t.fee.val ≤ amount.val ∧ (0 < fee_bps.val → 0 < t.fee.val) ∧
        t.total_repayment.val = amount.val + t.fee.val ∧
        t.balance_after_payout.val = pre.val - amount.val ∧
        t.balance_after_repayment.val = pre.val + t.fee.val ∧
        t.balance_after_payout.val + t.total_repayment.val = t.balance_after_repayment.val ⦄ := by
  unfold ops.flash.terms I128.Insts.CoreConvertFromU32.from
  step with SorobanLeanAeneas.ResultLemmas.i128_from_u32_spec fee_bps as ⟨k, hkv⟩
  rw [bps_from_same, bind_ok]
  step with flash_loan_fee_on_spec env k amount (by rw [hkv]; omega) (by rw [hkv]; omega)
    (by omega) as ⟨F, h, hh, hh0, hhle, hF⟩
  rw [hkv] at hF hh
  have hF0 : 0 ≤ F.val := by rw [hF]; split <;> omega
  have hFle : F.val ≤ amount.val := by rw [hF]; split <;> omega
  have hab := i128_bounds amount
  have hpb := i128_bounds pre
  obtain ⟨t1, _, ht1⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := amount.val + F.val) (by omega) (by omega)
  obtain ⟨t2, _, ht2⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := pre.val - amount.val) (by omega) (by omega)
  obtain ⟨t3, _, ht3⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := pre.val + F.val) (by omega) (by omega)
  rw [SorobanLeanAeneas.ResultLemmas.i128_checked_add_some amount F t1 ht1.symm,
    SorobanLeanAeneas.ResultLemmas.i128_checked_sub_some pre amount t2 ht2.symm,
    SorobanLeanAeneas.ResultLemmas.i128_checked_add_some pre F t3 ht3.symm]
  simp only [lift, bind_ok, core.option.Option.unwrap_or_else, WP.spec_ok]
  have hF' : F.val = (if 0 < fee_bps.val ∧ h = 0 then 1 else h) := by
    simpa [Int.natCast_pos] using hF
  refine ⟨h, hh, hF', hF0, hFle, fun hp => by rw [hF]; split <;> omega,
    ht1, ht2, ht3, by omega⟩

/-- **`book_fee` books the flash fee into cash and revenue.** For a fee
`F ≥ 0` in token units, the market's `cash` grows by exactly `F` and
`revenue` and `supplied` both grow by the same `s ≥ 0` shares (the fee's
RAY value `F * 10^(27-dec)` converted by `add_protocol_revenue`, floor
rounded and capped); nothing else changes and INV-ACCT-01 is preserved.
Never aborts under the hypotheses.

Hypotheses: INV-ACCT-01, `supply_index > 0`, `decimals < 27` (listed assets
have at most 18), the fee's RAY value and `cash + F` fit `i128`. -/
theorem book_fee_spec (c : market_cache.Cache) (fee : Std.I128)
    (hinv : SharesInv c) (hidx : 0 < c.supply_index.val) (hfee : 0 ≤ fee.val)
    (hdec : c.params.asset_decimals.val < 27)
    (hA : fee.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hcash : c.cash.val + fee.val < 2^127) :
    ops.flash.book_fee c fee ⦃ c' =>
      SharesInv c' ∧ c'.cash.val = c.cash.val + fee.val ∧
      ∃ s : Int, 0 ≤ s ∧ c'.revenue.val = c.revenue.val + s ∧
        c'.supplied.val = c.supplied.val + s ∧
        c' = { c with cash := c'.cash, revenue := c'.revenue, supplied := c'.supplied } ⦄ := by
  unfold ops.flash.book_fee
  simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok]
  have hp : (0 : Int) ≤ 10^(27 - c.params.asset_decimals.val) := by positivity
  step with from_asset_spec c.env fee c.params.asset_decimals hdec
    ⟨by nlinarith, hA⟩ as ⟨pf, hpf⟩
  step with add_protocol_revenue_spec c pf hinv hidx (by rw [hpf]; positivity) as ⟨c1, hc1, hz, hnz⟩
  have hc1eq : c1.cash = c.cash ∧ (∃ s : Int, 0 ≤ s ∧ c1.revenue.val = c.revenue.val + s ∧
      c1.supplied.val = c.supplied.val + s ∧
      c1 = { c with revenue := c1.revenue, supplied := c1.supplied }) := by
    by_cases h0 : pf.val = 0
    · rw [hz h0]; exact ⟨rfl, 0, le_refl _, by simp, by simp, rfl⟩
    · obtain ⟨s, hs0, _, hr, hs, heq⟩ := hnz h0
      refine ⟨by rw [heq], s, hs0, hr, hs, heq⟩
  obtain ⟨hcc, s, hs0, hr, hs, heq⟩ := hc1eq
  have hok : ∃ c2, market_cache.cash.Cache.credit_cash c1 fee = ok c2 :=
    (credit_cash_spec c1 fee).1.mpr ⟨hfee, by rw [hcc]; exact hcash⟩
  obtain ⟨c2, hc2⟩ := hok
  obtain ⟨hcv, hc2eq⟩ := (credit_cash_spec c1 fee).2 c2 hc2
  rw [hc2]
  simp only [WP.spec_ok]
  have hrev : c2.revenue = c1.revenue := by rw [hc2eq]
  have hsup : c2.supplied = c1.supplied := by rw [hc2eq]
  have hbor : c2.borrowed = c1.borrowed := by rw [hc2eq]
  refine ⟨?_, by rw [hcv, hcc], s, hs0, by rw [hrev, hr], by rw [hsup, hs], ?_⟩
  · unfold SharesInv at *; rw [hrev, hsup, hbor]; exact hc1
  · rw [hc2eq, heq]

end PoolAeneas.Proofs
