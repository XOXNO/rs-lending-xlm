import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.FloorCeilRescale

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

def exactFlashFee (principal : Int) (bps : Nat) : Int :=
  let rounded := (2 * (principal * bps) + 10000) / 20000
  if 0 < bps then max 1 rounded else rounded

def FitsFlashI128 (value : Int) : Prop :=
  -2^127 ≤ value ∧ value < 2^127

instance (value : Int) : Decidable (FitsFlashI128 value) := by
  unfold FitsFlashI128
  infer_instance

private theorem rate_conversion (bps : Std.U32) :
    ∃ k, I128.Insts.CoreConvertFromU32.from bps = ok k ∧ k.val = bps.val := by
  simp only [I128.Insts.CoreConvertFromU32.from, IScalar.tryMk]
  have bounded := U32.lt_succ_max bps
  generalize castValue : (bps.val : Int) = value
  have accepted := IScalar.tryMkOpt_eq IScalarTy.I128 value
  cases chosen : IScalar.tryMkOpt IScalarTy.I128 value with
  | none =>
    rw [chosen] at accepted
    exfalso
    apply accepted
    simp only [IScalar.inBounds, IScalarTy.numBits]
    omega
  | some k =>
    rw [chosen] at accepted
    exact ⟨k, rfl, accepted.1⟩

private theorem halfUp_flash_raw (principal : Int) (bps : Nat) :
    IsHalfUp (principal * bps) 10000 ((2 * (principal * bps) + 10000) / 20000) :=
  (IsHalfUp.iff_isFloor (by norm_num : (0 : Int) < 10000)).mpr (isFloor_ediv _ _ (by norm_num))

/-- The extracted fee helper returns the mathematical fee on every positive
    principal and admitted rate. Rate zero stays zero; a positive rate
    charges at least one unit even below the half-up threshold. -/
theorem flash_fee_returns_exact (env : Env) (amount : Std.I128) (bps : Std.U32)
    (positive : 0 < amount.val) (admittedBps : bps.val ≤ 10000) :
    ∃ k fee, I128.Insts.CoreConvertFromU32.from bps = ok k ∧
      math.fp.Bps.flash_loan_fee_on k env amount = ok fee ∧
      fee.val = exactFlashFee amount.val bps.val ∧
      0 ≤ fee.val ∧ fee.val ≤ amount.val := by
  obtain ⟨k, cast, kVal⟩ := rate_conversion bps
  have nonnegative : 0 ≤ k.val := by rw [kVal]; omega
  have rateBound : k.val ≤ 10000 := by rw [kVal]; omega
  obtain ⟨fee, evaluated, q, rounded, qNonnegative, qBound, feeValue⟩ :=
    spec_imp_eq_ok (flash_loan_fee_on_spec env k amount nonnegative rateBound (by omega))
  have qExact := IsHalfUp.unique (by norm_num : (0 : Int) < 10000)
    (by simpa only [kVal] using rounded) (halfUp_flash_raw amount.val bps.val)
  rw [kVal] at feeValue
  have castPositive : (0 : Int) < (bps.val : Int) ↔ 0 < bps.val := Int.natCast_pos
  simp only [castPositive] at feeValue
  have feeExact : fee.val = exactFlashFee amount.val bps.val := by
    rw [exactFlashFee, ← qExact, feeValue]
    by_cases ratePositive : 0 < bps.val
    · by_cases isZero : q = 0
      · simp [ratePositive, isZero]
      · simp [ratePositive, isZero, max_eq_right (by omega : (1 : Int) ≤ q)]
    · simp [ratePositive]
  refine ⟨k, fee, cast, evaluated, feeExact, ?_, ?_⟩ <;> rw [feeValue] <;> split <;> omega

/-- Exact signed-range classification in the implementation's order. The
    three checked operations have distinct predicates. The Aeneas panic
    result preserves their shared failure class and does not encode the
    Soroban contract error number. -/
theorem flash_terms_exact_or_overflow (env : Env) (amount : Std.I128)
    (bps : Std.U32) (pre : Std.I128)
    (positive : 0 < amount.val) (admittedBps : bps.val ≤ 10000) :
    let fee := exactFlashFee amount.val bps.val
    let result := ops.flash.terms env amount bps pre
    if ¬ FitsFlashI128 (amount.val + fee) then result = fail .panic
    else if ¬ FitsFlashI128 (pre.val - amount.val) then result = fail .panic
    else if ¬ FitsFlashI128 (pre.val + fee) then result = fail .panic
    else ∃ terms, result = ok terms ∧ terms.fee.val = fee ∧
      terms.total_repayment.val = amount.val + fee ∧
      terms.balance_after_payout.val = pre.val - amount.val ∧
      terms.balance_after_repayment.val = pre.val + fee ∧
      terms.balance_after_payout.val + terms.total_repayment.val = terms.balance_after_repayment.val := by
  dsimp only
  obtain ⟨k, fee, cast, evaluated, feeExact, _, _⟩ := flash_fee_returns_exact env amount bps positive admittedBps
  rw [← feeExact]
  have totalSpec := I128.checked_add_bv_spec amount fee
  have payoutSpec := I128.checked_sub_bv_spec pre amount
  have repaidSpec := I128.checked_add_bv_spec pre fee
  unfold ops.flash.terms
  simp only [cast, math.fp.Bps.from, core.convert.IntoFrom.into,
    core.convert.FromSame.from, evaluated, bind_ok, lift]
  rw [show I128.checked_add amount fee = core.num.checked_add_IScalar amount fee from rfl,
    show I128.checked_sub pre amount = core.num.checked_sub_IScalar pre amount from rfl,
    show I128.checked_add pre fee = core.num.checked_add_IScalar pre fee from rfl]
  cases total : core.num.checked_add_IScalar amount fee with
  | none =>
    rw [total] at totalSpec
    have notFit : ¬ FitsFlashI128 (amount.val + fee.val) := by
      intro fit
      apply totalSpec
      simp only [FitsFlashI128, I128.min_eq, I128.max_eq] at fit ⊢
      omega
    simp [notFit, core.option.Option.unwrap_or_else,
      ops.flash.terms.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  | some repayment =>
    rw [total] at totalSpec
    obtain ⟨totalLower, totalUpper, totalValue, _⟩ := totalSpec
    have totalFits : FitsFlashI128 (amount.val + fee.val) := by
      unfold FitsFlashI128
      simp only [I128.min_eq, I128.max_eq] at totalLower totalUpper
      omega
    simp only [totalFits, not_true_eq_false, ↓reduceIte, core.option.Option.unwrap_or_else, bind_ok]
    cases payout : core.num.checked_sub_IScalar pre amount with
    | none =>
      rw [payout] at payoutSpec
      have notFit : ¬ FitsFlashI128 (pre.val - amount.val) := by
        intro fit
        apply payoutSpec
        simp only [FitsFlashI128, I128.min_eq, I128.max_eq] at fit ⊢
        omega
      simp [notFit,
        ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
    | some afterPay =>
      rw [payout] at payoutSpec
      obtain ⟨payoutLower, payoutUpper, payoutValue, _⟩ := payoutSpec
      have payoutFits : FitsFlashI128 (pre.val - amount.val) := by
        unfold FitsFlashI128
        simp only [I128.min_eq, I128.max_eq] at payoutLower payoutUpper
        omega
      simp only [payoutFits, not_true_eq_false, ↓reduceIte, bind_ok]
      cases repaid : core.num.checked_add_IScalar pre fee with
      | none =>
        rw [repaid] at repaidSpec
        have notFit : ¬ FitsFlashI128 (pre.val + fee.val) := by
          intro fit
          apply repaidSpec
          simp only [FitsFlashI128, I128.min_eq, I128.max_eq] at fit ⊢
          omega
        simp [notFit,
          ops.flash.terms.closure_2.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
      | some afterRepay =>
        rw [repaid] at repaidSpec
        obtain ⟨repaidLower, repaidUpper, repaidValue, _⟩ := repaidSpec
        have repaidFits : FitsFlashI128 (pre.val + fee.val) := by
          unfold FitsFlashI128
          simp only [I128.min_eq, I128.max_eq] at repaidLower repaidUpper
          omega
        simp only [repaidFits, not_true_eq_false, ↓reduceIte, bind_ok]
        exact ⟨_, rfl, rfl, totalValue, payoutValue, repaidValue, by rw [payoutValue, totalValue, repaidValue]; ring⟩

private theorem flash_ray_conversion_overflow (env : Env) (fee : Std.I128) (decimals : Std.U32)
    (decimalsBelowRay : decimals.val < 27)
    (overflow : 2^127 ≤ fee.val * 10^(27 - decimals.val)) :
    math.fp.Ray.from_asset env fee decimals = fail .panic := by
  have rayDecimals : constants.shared.RAY_DECIMALS = 27#u32 := by
    unfold constants.shared.RAY_DECIMALS
    rfl
  have scale : math.fp_core.rescale_half_up env fee decimals constants.shared.RAY_DECIMALS = fail .panic := by
    unfold math.fp_core.rescale_half_up
    rw [rayDecimals]
    apply rescale_up_overflow
    · simpa using decimalsBelowRay
    · apply Or.inr
      simpa using (show ¬ (-2^127 ≤ fee.val * 10^(27 - decimals.val) ∧
        fee.val * 10^(27 - decimals.val) < 2^127) from fun fit => (not_lt_of_ge overflow) fit.2)
  unfold math.fp.Ray.from_asset
  rw [scale, bind_fail]

private theorem flash_cash_credit_overflow (market : market_cache.Cache) (fee : Std.I128)
    (feeNonnegative : 0 ≤ fee.val) (overflow : 2^127 ≤ market.cash.val + fee.val) :
    market_cache.cash.Cache.credit_cash market fee = fail .panic := by
  have nonnegative : fee ≥ 0#i128 := by simpa [IScalar.le_equiv] using feeNonnegative
  have rejected : core.num.checked_add_IScalar market.cash fee = none := by
    have added := I128.checked_add_bv_spec market.cash fee
    cases code : core.num.checked_add_IScalar market.cash fee with
    | none => rfl
    | some sum =>
      rw [code] at added
      have upper := added.2.1
      simp only [I128.max_eq] at upper
      omega
  unfold market_cache.cash.Cache.credit_cash validation.require_nonneg_amount
  rw [show I128.checked_add market.cash fee = core.num.checked_add_IScalar market.cash fee from rfl, rejected]
  simp [nonnegative, massert, lift, core.option.Option.unwrap_or_else,
    market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

def flashShareFloor (market : market_cache.Cache) (fee : Int) : Int :=
  (fee * 10^(27 - market.params.asset_decimals.val) * 10^27) / market.supply_index.val

def flashBookedShares (market : market_cache.Cache) (fee : Int) : Int :=
  min (min (2^127 - 1) (flashShareFloor market fee)) (2^127 - 1 - market.supplied.val)

/-- The exact result of the extracted fee booking, including both reachable
    arithmetic failure sites under its market and fee premises. Asset-to-RAY
    overflow precedes cash overflow; intermediate revenue minting succeeds. -/
theorem flash_book_fee_exact_or_overflow (market : market_cache.Cache) (fee : Std.I128)
    (sharesValid : SharesInv market) (positiveIndex : 0 < market.supply_index.val)
    (feeNonnegative : 0 ≤ fee.val) (decimalsBelowRay : market.params.asset_decimals.val < 27) :
    let result := ops.flash.book_fee market fee
    let shareDelta := flashBookedShares market fee.val
    if 2^127 ≤ fee.val * 10^(27 - market.params.asset_decimals.val) then result = fail .panic
    else if 2^127 ≤ market.cash.val + fee.val then result = fail .panic
    else ∃ next, result = ok next ∧ SharesInv next ∧ 0 ≤ shareDelta ∧
      next.cash.val = market.cash.val + fee.val ∧
      next.revenue.val = market.revenue.val + shareDelta ∧
      next.supplied.val = market.supplied.val + shareDelta ∧
      next = { market with cash := next.cash, revenue := next.revenue, supplied := next.supplied } := by
  dsimp only
  split
  · rename_i scaleOverflow
    unfold ops.flash.book_fee
    simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params, bind_ok]
    rw [flash_ray_conversion_overflow market.env fee market.params.asset_decimals decimalsBelowRay scaleOverflow, bind_fail]
  · rename_i scaleFits
    have rayFits : fee.val * 10^(27 - market.params.asset_decimals.val) < 2^127 := by omega
    split
    · rename_i cashOverflow
      have rayLower : -2^127 ≤ fee.val * 10^(27 - market.params.asset_decimals.val) :=
        le_trans (by norm_num) (mul_nonneg feeNonnegative (by positivity))
      obtain ⟨ray, scaled, rayValue⟩ := spec_imp_eq_ok
        (from_asset_spec market.env fee market.params.asset_decimals decimalsBelowRay ⟨rayLower, rayFits⟩)
      have rayNonnegative : 0 ≤ ray.val := by
        rw [rayValue]
        positivity
      obtain ⟨afterMint, minted, _, zero, nonzero⟩ := spec_imp_eq_ok
        (add_protocol_revenue_spec market ray sharesValid positiveIndex rayNonnegative)
      have sameCash : afterMint.cash = market.cash := by
        by_cases noFee : ray.val = 0
        · rw [zero noFee]
        · obtain ⟨_, _, _, _, _, shape⟩ := nonzero noFee
          rw [shape]
      unfold ops.flash.book_fee
      simp only [market_cache.Cache.impl.env, market_cache.Cache.impl.params,
        bind_ok, scaled, minted]
      apply flash_cash_credit_overflow afterMint fee feeNonnegative
      rwa [sameCash]
    · rename_i cashFits
      obtain ⟨next, booked, nextShares, cash, s, nonnegative, revenue, supplied, formula, shape⟩ :=
        spec_imp_eq_ok (book_fee_exact_spec market fee sharesValid positiveIndex feeNonnegative
          decimalsBelowRay rayFits (by omega))
      have floor := isFloor_ediv (fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
        market.supply_index.val positiveIndex
      have shares := formula (flashShareFloor market fee.val) floor
      change s = flashBookedShares market fee.val at shares
      rw [← shares]
      exact ⟨next, booked, nextShares, nonnegative, cash, revenue, supplied, shape⟩

private theorem succeeded_booking (market next : market_cache.Cache) (fee : Std.I128)
    (sharesValid : SharesInv market) (positiveIndex : 0 < market.supply_index.val)
    (feeNonnegative : 0 ≤ fee.val) (decimalsBelowRay : market.params.asset_decimals.val < 27)
    (booked : ops.flash.book_fee market fee = ok next) :
    SharesInv next ∧ 0 ≤ flashBookedShares market fee.val ∧
      next.cash.val = market.cash.val + fee.val ∧
      next.revenue.val = market.revenue.val + flashBookedShares market fee.val ∧
      next.supplied.val = market.supplied.val + flashBookedShares market fee.val ∧
      next = { market with cash := next.cash, revenue := next.revenue, supplied := next.supplied } := by
  have outcome := flash_book_fee_exact_or_overflow market fee sharesValid positiveIndex feeNonnegative decimalsBelowRay
  dsimp only at outcome
  rw [booked] at outcome
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  split at outcome
  · exact (fail_not_ok outcome.symm).elim
  obtain ⟨actual, found, h⟩ := outcome
  simpa only [ok.injEq.mp found] using h

/-- A returned extracted finalization books the same fee that the term
    calculation selected. The final supply entry ceiling excludes saturation,
    so the cash credit and both share increases use the uncapped floor. The
    floor remainder is nonnegative and strictly below one supply-index unit. -/
theorem flash_finalize_from_terms_exact (env : Env) (market next : market_cache.Cache)
    (amount pre : Std.I128) (terms : ops.flash.FlashTerms)
    (marketValid : PoolInv market) (params : ParamsOk market) (positive : 0 < amount.val)
    (computed : ops.flash.terms env amount market.params.flashloan_fee pre = ok terms)
    (finalized : ops.flash.finalize env market terms.fee = ok next) :
    let fee := exactFlashFee amount.val market.params.flashloan_fee.val
    let numerator := fee * 10^(27 - market.params.asset_decimals.val) * 10^27
    let shareDelta := flashShareFloor market fee
    terms.fee.val = fee ∧ 0 ≤ shareDelta ∧
      next.cash.val = market.cash.val + fee ∧
      next.revenue.val = market.revenue.val + shareDelta ∧
      next.supplied.val = market.supplied.val + shareDelta ∧
      0 ≤ numerator - shareDelta * market.supply_index.val ∧
      numerator - shareDelta * market.supply_index.val < market.supply_index.val ∧
      EntryFits next.supplied.val next.supply_index.val ∧ EntryFits next.borrowed.val next.borrow_index.val ∧
      PoolInv next ∧
      next = { market with cash := next.cash, revenue := next.revenue, supplied := next.supplied } := by
  dsimp only
  obtain ⟨decimals, admittedRate⟩ := params
  have outcome := flash_terms_exact_or_overflow env amount market.params.flashloan_fee pre positive (by omega)
  dsimp only at outcome
  rw [computed] at outcome
  have computedFee : terms.fee.val = exactFlashFee amount.val market.params.flashloan_fee.val := by
    split at outcome
    · exact (fail_not_ok outcome.symm).elim
    split at outcome
    · exact (fail_not_ok outcome.symm).elim
    split at outcome
    · exact (fail_not_ok outcome.symm).elim
    obtain ⟨actual, found, exactFee, _⟩ := outcome
    simpa only [ok.injEq.mp found] using exactFee
  obtain ⟨_, fee, _, _, feeValue, feeNonnegative, _⟩ :=
    flash_fee_returns_exact env amount market.params.flashloan_fee positive (by omega)
  have nonnegative : 0 ≤ terms.fee.val := by rw [computedFee, ← feeValue]; exact feeNonnegative
  have positiveIndex : 0 < market.supply_index.val := by have := marketValid.si_lo; omega
  unfold ops.flash.finalize at finalized
  obtain ⟨bookedMarket, booked, tail⟩ := bind_eq_ok finalized
  obtain ⟨u, guarded, output⟩ := bind_eq_ok tail
  rw [commit_eq, bind_ok] at output
  simp only [events.emit_market_state, bind_ok, ok.injEq] at output
  subst next
  obtain ⟨nextShares, bookedNonnegative, cash, revenue, supplied, shape⟩ :=
    succeeded_booking market bookedMarket terms.fee marketValid.shares positiveIndex nonnegative
      (by omega) booked
  have sameSupplyIndex : bookedMarket.supply_index = market.supply_index := by rw [shape]
  have sameBorrowIndex : bookedMarket.borrow_index = market.borrow_index := by rw [shape]
  have allowed := (require_within_entry_ceiling_spec env bookedMarket
    (by have := nextShares.1; have := nextShares.2.1; omega)
    (by rw [sameSupplyIndex]; omega)
    nextShares.2.2 (by rw [sameBorrowIndex]; have := marketValid.bi_lo; omega)).mp ⟨u, guarded⟩
  have marketBelowMax : MaxMarketEntry < (2^127 - 1 : Int) := by unfold MaxMarketEntry; norm_num
  have headroom : 2^127 - 1 - market.supplied.val ≤ (2^127 - 1 : Int) := by
    have revenueNonnegative := marketValid.shares.1
    have revenueBelowSupply := marketValid.shares.2.1
    omega
  have canUseFloor : flashShareFloor market terms.fee.val < 2^127 - 1 - market.supplied.val := by
    by_contra! reachesCap
    have saturated : flashBookedShares market terms.fee.val = 2^127 - 1 - market.supplied.val := by
      unfold flashBookedShares
      exact min_eq_right (le_min headroom reachesCap)
    have supplyLimit := allowed.1.1
    rw [supplied, saturated] at supplyLimit
    omega
  have direct : flashBookedShares market terms.fee.val = flashShareFloor market terms.fee.val := by
    unfold flashBookedShares
    rw [min_eq_right (by omega : flashShareFloor market terms.fee.val ≤ 2^127 - 1),
      min_eq_left (le_of_lt canUseFloor)]
  rw [direct, computedFee] at bookedNonnegative revenue supplied
  rw [computedFee] at cash
  have remainder := isFloor_ediv
    (exactFlashFee amount.val market.params.flashloan_fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
    market.supply_index.val positiveIndex
  change IsFloor _ _ (flashShareFloor market (exactFlashFee amount.val market.params.flashloan_fee.val)) at remainder
  unfold IsFloor at remainder
  rw [ite_eq_left positiveIndex] at remainder
  have invariant : PoolInv bookedMarket :=
    marketValid.of_eq nextShares
      (by have := marketValid.cash; rw [cash]; omega) sameSupplyIndex sameBorrowIndex
  exact ⟨computedFee, bookedNonnegative, cash, revenue, supplied, by linarith, by linarith,
    allowed.1, allowed.2, invariant, shape⟩

end PoolAeneas.Proofs
