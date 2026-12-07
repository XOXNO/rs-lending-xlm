import SorobanLeanAeneas.HostBridge
import OracleAeneas.Proofs.Observation
import OracleAeneas.Proofs.LpManipulation
import FixedPoint.FloorCeilSpec
import Audit

/-! # OracleAeneas ↔ SorobanLean Host Correspondence & Contract Invariants

1. **I256 & U256 Host Correspondence** (`oracle_aeneas.aeneas_oracle_shim.*` ↔
   `SorobanLeanAeneas.HostBridge.*`, `SorobanLean.Host.Math.*`, `SorobanLean.SDK.Int256.*`):
   - Signed `I256` (`from_i128`, `to_i128`, `add`, `sub`, `mul`, `div`, `rem_euclid`)
     and host division error correspondence (zero divisor, `I256.MIN / -1`).
   - Complete unsigned `U256` (`from_u32`, `from_u128`, `to_u128`, `add`, `sub`, `mul`,
     `div`, `checked_mul`, `PartialEq`, `PartialOrd`, zero-divisor trap).
   - Negative `i128` -> `U256` / host-division rejection: `IScalar.hcast .U128` wraps
     negative `i128` into `≥ 2^127` (sign loss), and every guarded `OracleAeneas` /
     `Bps` entry point rejects `≤ 0` inputs before reaching `U256` or host division.
2. **`price-aggregator` Invariants** (faithful to `contracts/price-aggregator/src/{tolerance,engine,admin}.rs`
   and `common/src/validation.rs`):
   - `withinToleranceBand` (via Aeneas `math.fp.Bps.try_from_fraction`): total, symmetric,
     rejects `≤ 0` prices, and enforces half-up BPS ratio `≤ upper_ratio_bps`.
   - `midpointPriceOrZero`: overflow-safe (`0` on `i128` sum overflow) and bracketed in
     `[min p1 p2, max p1 p2]` whenever the sum fits `i128`.
   - Dual-leg `blendTwo` & `outcomeFailure`: stale leg or market age-spread `> 3600s`
     rejects with `PriceFeedStale`; tolerance failure rejects with `UnsafePriceNotAllowed`;
     partial/empty legs always reject; accepted prices satisfy positivity, sanity bounds,
     and `[min p1 p2, max p1 p2]`.
   - `setSanityBand` tightening monotonicity: only narrows `[min, max]`, never bypasses
     `MAX_REASONABLE_PRICE_WAD` or single-source/LP band caps, and preserves price inclusion.
3. **`xoxno-oracle` Byzantine Median Safety** (faithful to `contracts/xoxno-oracle/src/aggregation.rs`):
   - Insertion sort (`sortedCopy`) produces a sorted permutation of the cluster.
   - `spreadFreeClusterSize` (`max (2*(n - T) + 1) (2*T - 1)`) guarantees that fewer than
     `threshold` malicious signers cannot move the lower median outside `[honestMin, honestMax]`,
     and smaller clusters are gated by `withinSpread`.
-/

namespace SorobanBridge.OracleHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open FixedPoint.Spec FixedPoint.HalfUpSpec
open SorobanLeanAeneas.ResultLemmas
open _root_.aeneas_oracle_shim
open oracle_aeneas
open OracleAeneas.Proofs

/-! ## 1. I256 Host Correspondence -/

theorem i256_from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem i256_to_i128_eq_bridge (v : Int) :
    I256.to_i128 v = SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem i256_add_eq_host (lhs rhs : Math.Word) :
    I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem i256_sub_eq_host (lhs rhs : Math.Word) :
    I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem i256_mul_eq_host (lhs rhs : Math.Word) :
    I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem i256_div_eq_host (lhs rhs : Math.Word) :
    I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem i256_rem_eq_host (lhs rhs : Math.Word) :
    I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

theorem i256_div_zero_error (lhs : Math.Word) :
    I256.div lhs.toInt 0 = fail .divisionByZero ∧
    Math.i256_div lhs 0#256 = .error .arithDomain :=
  ⟨by simp [I256.div], Math.i256_div_zero rfl⟩

theorem i256_div_overflow_error :
    I256.div I256.MIN (-1) = fail .integerOverflow ∧
    Math.i256_div (BitVec.intMin 256) (-1#256) = .error .arithDomain := by
  refine ⟨?_, Math.i256_div_overflow rfl rfl⟩
  unfold I256.div I256.checked I256.MIN I256.MAX
  norm_num

/-! ## 2. Complete U256 Host Correspondence -/

private theorem u256_checked_eq_bridge (v : Nat) :
    U256.checked v = SorobanLeanAeneas.HostBridge.U256.checked v := by
  unfold U256.checked U256.MAX SorobanLeanAeneas.HostBridge.U256.checked
  simp only [show (v ≤ 2^256 - 1) = (v < 2^256) from propext ⟨by omega, by omega⟩]

theorem u256_from_u32_eq_sdk (env : Unit) (u : Std.U32) :
    U256.from_u32 env u = ok (SorobanLean.SDK.Int256.U256.from_u32 u.bv).toNat := by
  unfold U256.from_u32
  rw [SorobanLean.SDK.Int256.U256.from_u32_spec]
  rfl

theorem u256_from_u128_eq_sdk (env : Unit) (u : Std.U128) :
    U256.from_u128 env u = ok (SorobanLean.SDK.Int256.U256.from_u128 u.bv).toNat :=
  SorobanLeanAeneas.HostBridge.U256.from_u128_eq_sdk u

theorem u256_to_u128_eq_bridge (v : Nat) :
    U256.to_u128 v = SorobanLeanAeneas.HostBridge.U256.to_u128 v := rfl

theorem u256_to_u128_eq_sdk (w : Math.Word) :
    (do let o ← U256.to_u128 w.toNat; ok (o.map UScalar.bv)) =
      ok (SorobanLean.SDK.Int256.U256.to_u128 w) := by
  unfold U256.to_u128
  have htm := UScalar.tryMkOpt_eq .U128 w.toNat
  have hsdk := SorobanLean.SDK.Int256.U256.to_u128_spec w
  cases ho : UScalar.tryMkOpt .U128 w.toNat with
  | none =>
    rw [ho] at htm
    simp only [UScalar.inBounds, UScalarTy.numBits] at htm
    have hge : ¬ w.toNat < 2 ^ 128 := by omega
    rw [ite_eq_right hge] at hsdk
    have hnone : SorobanLean.SDK.Int256.U256.to_u128 w = none := by
      cases hs : SorobanLean.SDK.Int256.U256.to_u128 w <;> simp_all
    simp [hnone]
  | some u =>
    rw [ho] at htm
    have hlt : w.toNat < 2 ^ 128 := by
      simp only [UScalar.inBounds, UScalarTy.numBits] at htm; omega
    rw [ite_eq_left hlt] at hsdk
    cases hs : SorobanLean.SDK.Int256.U256.to_u128 w with
    | none => simp [hs] at hsdk
    | some bv =>
      rw [hs] at hsdk
      simp only [Option.map_some, Option.some.injEq] at hsdk
      have hbv : u.bv = bv := BitVec.eq_of_toNat_eq (htm.1.trans hsdk.symm)
      simp [hbv]

theorem u256_add_eq_bridge (a b : Nat) :
    U256.add a b = SorobanLeanAeneas.HostBridge.U256.add a b :=
  u256_checked_eq_bridge (a + b)

theorem u256_sub_eq_bridge (a b : Nat) :
    U256.sub a b = SorobanLeanAeneas.HostBridge.U256.sub a b := rfl

theorem u256_mul_eq_bridge (a b : Nat) :
    U256.mul a b = SorobanLeanAeneas.HostBridge.U256.mul a b :=
  u256_checked_eq_bridge (a * b)

theorem u256_div_eq_bridge (a b : Nat) :
    U256.div a b = SorobanLeanAeneas.HostBridge.U256.div a b := rfl

theorem u256_add_eq_host (lhs rhs : Math.Word) :
    U256.add lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_add lhs rhs).map BitVec.toNat) := by
  rw [u256_add_eq_bridge]
  exact SorobanLeanAeneas.HostBridge.U256.add_eq_host lhs rhs

theorem u256_sub_eq_host (lhs rhs : Math.Word) :
    U256.sub lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_sub lhs rhs).map BitVec.toNat) :=
  SorobanLeanAeneas.HostBridge.U256.sub_eq_host lhs rhs

theorem u256_mul_eq_host (lhs rhs : Math.Word) :
    U256.mul lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_mul lhs rhs).map BitVec.toNat) := by
  rw [u256_mul_eq_bridge]
  exact SorobanLeanAeneas.HostBridge.U256.mul_eq_host lhs rhs

theorem u256_div_eq_host (lhs rhs : Math.Word) :
    U256.div lhs.toNat rhs.toNat =
      SorobanLeanAeneas.HostBridge.U256.hostResult ((Math.u256_div lhs rhs).map BitVec.toNat) .divisionByZero :=
  SorobanLeanAeneas.HostBridge.U256.div_eq_host lhs rhs

theorem u256_div_zero_error (lhs : Math.Word) :
    U256.div lhs.toNat 0 = fail .divisionByZero ∧
    Math.u256_div lhs 0#256 = .error .arithDomain :=
  ⟨by simp [U256.div], Math.u256_div_zero rfl⟩

theorem u256_checked_mul_eq_host (lhs rhs : Math.Word) :
    U256.checked_mul lhs.toNat rhs.toNat =
      ok ((Math.u256_checked_mul lhs rhs).map BitVec.toNat) := by
  unfold U256.checked_mul U256.MAX
  rw [Math.u256_checked_mul_spec]
  unfold Math.unsignedRange
  by_cases h : lhs.toNat * rhs.toNat < 2 ^ 256
  · have hle : lhs.toNat * rhs.toNat ≤ 2 ^ 256 - 1 := by omega
    rw [ite_eq_left hle, ite_eq_left h]
  · have hgt : ¬ (lhs.toNat * rhs.toNat ≤ 2 ^ 256 - 1) := by omega
    rw [ite_eq_right hgt, ite_eq_right h]

theorem u256_checked_mul_eq_sdk (lhs rhs : Math.Word) :
    (do let o ← U256.checked_mul lhs.toNat rhs.toNat; ok o.toList) =
      ok (match SorobanLean.SDK.Int256.U256.checked_mul lhs rhs with
          | .ok o => (o.map BitVec.toNat).toList
          | .error _ => []) := by
  rw [u256_checked_mul_eq_host]
  simp [SorobanLean.SDK.Int256.U256.checked_mul]

theorem u256_partialEq_eq_host (lhs rhs : Math.Word) :
    U256.Insts.CoreCmpPartialEqU256.eq lhs.toNat rhs.toNat = ok (lhs == rhs) ∧
    core.cmp.PartialEq.ne.trait_default oracle_aeneas.aeneas_oracle_shim.U256.Insts.CoreCmpPartialEqU256
      lhs.toNat rhs.toNat = ok (lhs != rhs) := by
  have heq : decide (lhs.toNat = rhs.toNat) = (lhs == rhs) := by
    by_cases h : lhs = rhs
    · subst h; simp
    · have hne : lhs.toNat ≠ rhs.toNat := fun hnat => h (BitVec.eq_of_toNat_eq hnat)
      simp [h, hne]
  constructor
  · unfold U256.Insts.CoreCmpPartialEqU256.eq; rw [heq]
  · simp [core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
      U256.Insts.CoreCmpPartialEqU256.eq, heq, bne]

theorem u256_partialOrd_eq_host (lhs rhs : Math.Word) :
    U256.Insts.CoreCmpPartialOrdU256.partial_cmp lhs.toNat rhs.toNat =
      ok (some (compare lhs.toNat rhs.toNat)) ∧
    core.cmp.PartialOrd.lt.trait_default oracle_aeneas.aeneas_oracle_shim.U256.Insts.CoreCmpPartialOrdU256
      lhs.toNat rhs.toNat = ok (lhs.ult rhs) ∧
    core.cmp.PartialOrd.le.trait_default oracle_aeneas.aeneas_oracle_shim.U256.Insts.CoreCmpPartialOrdU256
      lhs.toNat rhs.toNat = ok (lhs.ule rhs) ∧
    core.cmp.PartialOrd.gt.trait_default oracle_aeneas.aeneas_oracle_shim.U256.Insts.CoreCmpPartialOrdU256
      lhs.toNat rhs.toNat = ok (rhs.ult lhs) ∧
    core.cmp.PartialOrd.ge.trait_default oracle_aeneas.aeneas_oracle_shim.U256.Insts.CoreCmpPartialOrdU256
      lhs.toNat rhs.toNat = ok (rhs.ule lhs) := by
  refine ⟨rfl, ?_, ?_, ?_, ?_⟩
  · rw [U256.lt_eq]; rfl
  · rw [U256.le_eq]; rfl
  · simp only [core.cmp.PartialOrd.gt.trait_default, core.cmp.PartialOrd.gt.default,
      core.cmp.PartialOrd.gt_body, U256.Insts.CoreCmpPartialOrdU256.partial_cmp,
      BitVec.ult, compare, compareOfLessAndEq]
    split
    · simp; omega
    · split <;> simp <;> omega
  · rw [U256.ge_eq]; rfl

/-! ### Negative `i128` -> `U256` & Host Division Rejection -/

/-- Casting a negative `i128` via `IScalar.hcast .U128` wraps two's complement to `2^128 + i.val ≥ 2^127`,
never preserving the negative sign — which is why guarded entry points must reject `≤ 0` first. -/
theorem negative_i128_hcast_u128_wraps (i : Std.I128) (hneg : i.val < 0) :
    ((IScalar.hcast .U128 i).val : Int) = 2 ^ 128 + i.val ∧
    2 ^ 127 ≤ (IScalar.hcast .U128 i).val := by
  have hval : i.val = if 2 * i.bv.toNat < 2 ^ 128 then (i.bv.toNat : Int)
      else (i.bv.toNat : Int) - 2 ^ 128 := by
    simp only [IScalar.val, BitVec.toInt]; rfl
  have hbv : (IScalar.hcast .U128 i).bv = i.bv := by
    unfold IScalar.hcast IScalarTy.numBits; simp
  have hnat : (IScalar.hcast .U128 i).val = i.bv.toNat := congrArg BitVec.toNat hbv
  have hlt : i.bv.toNat < 2 ^ 128 := i.bv.isLt
  split at hval <;> omega

/-- Guarded oracle & fixed-point entry points reject `≤ 0` / `< 0` `i128` inputs cleanly
before any `u128`/`U256` cast or host division is reached. -/
theorem negative_i128_rejected_before_u256 (env : aeneas_oracle_shim.Env)
    (i : Std.I128) (hneg : i.val < 0) (dec : Std.U32)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128)
    (hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0) :
    oracle.observation.try_normalize_positive_price i dec = ok none ∧
    (∃ r, oracle.observation.try_amount_to_wad i dec = ok (.Err .InvalidPrice) ∧ r = ()) ∧
    oracle.lp.fair_lp_price_wad env a b s = ok (.Err .InvalidPrice) ∧
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Err .InvalidPrice) ∧
    math.fp_core.try_mul_div_half_up env a.price_wad b.price_wad i = ok none := by
  refine ⟨try_normalize_positive_price_rejects_nonpos i dec (by omega), ?_,
    fair_lp_price_wad_rejects_degenerate env a b s hdeg,
    fair_stable_lp_price_wad_rejects_degenerate env a b s amp hdeg, ?_⟩
  · obtain ⟨r, hr, hspec⟩ := spec_ok_eq (try_amount_to_wad_spec i dec)
    cases r with
    | Ok q => exfalso; omega
    | Err e => exact ⟨(), by rw [hr, hspec.1], rfl⟩
  · obtain ⟨o, ho, hspec⟩ := spec_ok_eq
      (try_mul_div_half_up_rejects env a.price_wad b.price_wad i (Or.inr (Or.inr (by omega))))
    rw [ho, hspec]

/-! ## 3. `price-aggregator` Invariants -/

structure OracleTolerance where
  lower_ratio_bps : Std.U32
  upper_ratio_bps : Std.U32

/-- Model of `contracts/price-aggregator/src/tolerance.rs::within_tolerance_band`
directly calling extracted `math.fp.Bps.try_from_fraction`. -/
def withinToleranceBand (env : aeneas_oracle_shim.Env) (anchor primary : Std.I128)
    (tol : OracleTolerance) : Result Bool := do
  let high := core.cmp.impls.OrdI128.max anchor primary
  let low := core.cmp.impls.OrdI128.min anchor primary
  let opt ← math.fp.Bps.try_from_fraction env high low
  match opt with
  | none => ok false
  | some upper_ratio_bps =>
    let tol_bps ← IScalar.tryMk .I128 (tol.upper_ratio_bps.val : Int)
    ok (decide (upper_ratio_bps.val ≤ tol_bps.val))

theorem bps_try_from_fraction_spec (env : aeneas_oracle_shim.Env) (num den : Std.I128) :
    math.fp.Bps.try_from_fraction env num den ⦃ o =>
      match o with
      | some b => 0 ≤ num.val ∧ 0 < den.val ∧ IsHalfUp (num.val * 10000) den.val b.val
      | none => num.val < 0 ∨ den.val ≤ 0 ∨
          ∀ q : Int, IsHalfUp (num.val * 10000) den.val q → 2 ^ 127 ≤ q ⦄ := by
  unfold math.fp.Bps.try_from_fraction
  have hB : (constants.production.shared.BPS : Std.I128).val = 10000 := by
    unfold constants.production.shared.BPS; simp
  by_cases hneg : num.val < 0 ∨ den.val ≤ 0
  · step with try_mul_div_half_up_rejects env num constants.production.shared.BPS den
      (by rcases hneg with h | h <;> simp [h]) as ⟨o, ho⟩
    subst ho
    simp only [core.option.Option.map_none, WP.spec_ok]
    rcases hneg with h | h <;> [exact Or.inl h; exact Or.inr (Or.inl h)]
  · step with try_mul_div_half_up_spec env num constants.production.shared.BPS den
      (by omega) (by rw [hB]; omega) (by omega) as ⟨o, ho⟩
    cases o with
    | none =>
      simp only [core.option.Option.map_none, WP.spec_ok]
      rw [hB] at ho
      exact Or.inr (Or.inr ho)
    | some q =>
      simp only [core.option.Option.map_some, P.Insts.CoreOpsFunctionFnOnceTupleI128Bps,
        P.Insts.CoreOpsFunctionFnOnceTupleI128Bps.call_once, math.fp.Bps.constructor,
        bind_tc_ok, WP.spec_ok]
      rw [hB] at ho
      exact ⟨by omega, by omega, ho⟩

/-- `withinToleranceBand` is total (never aborts), rejects `≤ 0` prices, and when
returning `ok true`, guarantees `0 < anchor`, `0 < primary`, and `IsHalfUp (max * 10000) min r`
with `r ≤ tol.upper_ratio_bps`. -/
theorem withinToleranceBand_spec (env : aeneas_oracle_shim.Env) (anchor primary : Std.I128)
    (tol : OracleTolerance) :
    withinToleranceBand env anchor primary tol ⦃ b =>
      (anchor.val ≤ 0 ∨ primary.val ≤ 0 → b = false) ∧
      (b = true → 0 < anchor.val ∧ 0 < primary.val ∧
        ∃ r : Int, IsHalfUp (max anchor.val primary.val * 10000) (min anchor.val primary.val) r ∧
          r ≤ (tol.upper_ratio_bps.val : Int)) ⦄ := by
  unfold withinToleranceBand
  have hmax := core.cmp.impls.OrdI128.max_val anchor primary
  have hmin := core.cmp.impls.OrdI128.min_val anchor primary
  step with bps_try_from_fraction_spec env (core.cmp.impls.OrdI128.max anchor primary)
    (core.cmp.impls.OrdI128.min anchor primary) as ⟨opt, hopt⟩
  cases opt with
  | none =>
    simp only [WP.spec_ok]
    exact ⟨fun _ => trivial, fun h => by cases h⟩
  | some r =>
    obtain ⟨hnum, hden, hhu⟩ := hopt
    simp only [hmax, hmin] at hnum hden hhu
    have htolb := u32_bounds tol.upper_ratio_bps
    step with i128_from_u32_spec tol.upper_ratio_bps as ⟨tol_bps, htol⟩
    refine ⟨fun hle => by exfalso; omega, fun htrue => ?_⟩
    have hle : r.val ≤ tol_bps.val := of_decide_eq_true htrue
    exact ⟨by omega, by omega, r.val, hhu, by omega⟩

/-- Symmetry of `withinToleranceBand`: swapping `anchor` and `primary` yields the
exact same `Result Bool`. -/
theorem withinToleranceBand_symm (env : aeneas_oracle_shim.Env) (anchor primary : Std.I128)
    (tol : OracleTolerance) :
    withinToleranceBand env anchor primary tol = withinToleranceBand env primary anchor tol := by
  have hmax : core.cmp.impls.OrdI128.max anchor primary =
      core.cmp.impls.OrdI128.max primary anchor := by
    apply IScalar.eq_of_val_eq
    simp only [core.cmp.impls.OrdI128.max_val]; omega
  have hmin : core.cmp.impls.OrdI128.min anchor primary =
      core.cmp.impls.OrdI128.min primary anchor := by
    apply IScalar.eq_of_val_eq
    simp only [core.cmp.impls.OrdI128.min_val]; omega
  unfold withinToleranceBand
  rw [hmax, hmin]

/-- Model of `contracts/price-aggregator/src/tolerance.rs::midpoint_price_or_zero`. -/
def midpointPriceOrZero (anchor_price primary_price : Std.I128) : Std.I128 :=
  match I128.checked_add anchor_price primary_price with
  | none => 0#i128
  | some sum =>
    match IScalar.tryMkOpt .I128 (Int.tdiv sum.val 2) with
    | some q => q
    | none => 0#i128

private theorem int_tdiv_two_bracket (a b : Int) :
    min a b ≤ Int.tdiv (a + b) 2 ∧ Int.tdiv (a + b) 2 ≤ max a b := by
  have h1 : Int.tdiv (a + b) 2 * 2 + Int.tmod (a + b) 2 = a + b := by
    rw [Int.mul_comm]; exact Int.mul_tdiv_add_tmod (a + b) 2
  have h2 : (Int.tmod (a + b) 2).natAbs < 2 := by
    rw [Int.natAbs_tmod]; exact Nat.mod_lt _ (by omega)
  have hm : -1 ≤ Int.tmod (a + b) 2 ∧ Int.tmod (a + b) 2 ≤ 1 := by omega
  omega

/-- **`midpointPriceOrZero` overflow safety & `[min, max]` bracketing.**
1. Always in `[-2^127, 2^127)` (never panics or traps).
2. Returns `0` when `anchor_price + primary_price` overflows `i128`.
3. When `anchor_price + primary_price` fits in `i128`, returns
   `Int.tdiv (anchor_price + primary_price) 2 ∈ [min anchor_price primary_price, max anchor_price primary_price]`.
4. When `0 ≤ anchor_price` and `0 ≤ primary_price`, `0 ≤ midpointPriceOrZero`. -/
theorem midpointPriceOrZero_spec (anchor_price primary_price : Std.I128) :
    let m := midpointPriceOrZero anchor_price primary_price
    (-2 ^ 127 ≤ m.val ∧ m.val < 2 ^ 127) ∧
    (¬ (-2 ^ 127 ≤ anchor_price.val + primary_price.val ∧
         anchor_price.val + primary_price.val < 2 ^ 127) → m.val = 0) ∧
    (-2 ^ 127 ≤ anchor_price.val + primary_price.val ∧
      anchor_price.val + primary_price.val < 2 ^ 127 →
      m.val = Int.tdiv (anchor_price.val + primary_price.val) 2 ∧
      min anchor_price.val primary_price.val ≤ m.val ∧
      m.val ≤ max anchor_price.val primary_price.val) ∧
    (0 ≤ anchor_price.val ∧ 0 ≤ primary_price.val → 0 ≤ m.val) := by
  have hadd := I128.checked_add_bv_spec anchor_price primary_price
  unfold midpointPriceOrZero
  rw [show I128.checked_add anchor_price primary_price =
      core.num.checked_add_IScalar anchor_price primary_price from rfl]
  cases hc : core.num.checked_add_IScalar anchor_price primary_price with
  | none =>
    rw [hc] at hadd
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hadd
    have h0 : (0#i128 : Std.I128).val = 0 := by simp
    dsimp only
    refine ⟨by simp [h0], fun _ => h0, fun hfit => by omega, fun _ => by omega⟩
  | some s =>
    rw [hc] at hadd
    obtain ⟨hs_lo, hs_hi, hs_val, _⟩ := hadd
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs_lo hs_hi
    have hdiv_bounds : -2 ^ 127 ≤ Int.tdiv s.val 2 ∧ Int.tdiv s.val 2 < 2 ^ 127 := by
      have ⟨h1, h2⟩ := int_tdiv_two_bracket anchor_price.val primary_price.val
      have ha := i128_bounds anchor_price; have hb := i128_bounds primary_price
      rw [hs_val]; omega
    obtain ⟨q, hq, hqv⟩ := tryMkOpt_i128_of_bounds hdiv_bounds.1 hdiv_bounds.2
    simp only [hq]
    have hqb := i128_bounds q
    have hbr := int_tdiv_two_bracket anchor_price.val primary_price.val
    refine ⟨hqb, fun hnot => by exfalso; omega, fun _ => ?_, fun hnn => ?_⟩
    · rw [hqv, hs_val]; exact ⟨rfl, hbr.1, hbr.2⟩
    · rw [hqv, hs_val]
      have hmin0 : 0 ≤ min anchor_price.val primary_price.val := by omega
      omega

/-! ### Dual-Leg Blending, Staleness, Age-Spread & Sanity Band (`engine.rs`, `admin.rs`) -/

inductive FeedNature where
  | market
  | protocol
  deriving DecidableEq, Repr

structure Reading where
  price_wad : Std.I128
  timestamp : Std.U64
  newest_timestamp : Std.U64
  stale : Bool
  nature : FeedNature

inductive AggOracleError where
  | OracleNotConfigured
  | PriceFeedStale
  | UnsafePriceNotAllowed
  | InvalidPrice
  | SanityBoundViolated
  | SanityBandMustTighten
  | InvalidSanityBounds
  | SanityBandTooWideForSingleSource
  | NoLastPrice
  deriving DecidableEq, Repr

structure AssetOracleBand where
  min_sanity_price_wad : Std.I128
  max_sanity_price_wad : Std.I128
  tolerance : OracleTolerance
  has_lp_source : Bool
  exempt_from_band_cap : Bool

structure Outcome where
  price_wad : Std.I128
  timestamp : Std.U64
  newest_timestamp : Std.U64
  first_wad : Std.I128
  second_wad : Std.I128
  stale : Bool
  deviation : Bool
  err : Option AggOracleError

def maxLegAgeSpreadSeconds : Nat := 3600

def absDiffU64 (a b : Std.U64) : Nat :=
  if a.val ≥ b.val then a.val - b.val else b.val - a.val

/-- Model of `contracts/price-aggregator/src/engine.rs::blend` for `Legs::Two`. -/
def blendTwo (env : aeneas_oracle_shim.Env) (oracle : AssetOracleBand)
    (primary anchor : Reading) : Result Outcome := do
  let spreadBounded := decide (primary.nature = .market ∧ anchor.nature = .market)
  let ageSpread := absDiffU64 primary.newest_timestamp anchor.newest_timestamp
  let stale := primary.stale || anchor.stale ||
    (spreadBounded && decide (ageSpread > maxLegAgeSpreadSeconds))
  let ts := if primary.timestamp.val ≤ anchor.timestamp.val
            then primary.timestamp else anchor.timestamp
  let nts := if primary.newest_timestamp.val ≤ anchor.newest_timestamp.val
             then primary.newest_timestamp else anchor.newest_timestamp
  let within ← withinToleranceBand env anchor.price_wad primary.price_wad oracle.tolerance
  let price := midpointPriceOrZero anchor.price_wad primary.price_wad
  ok {
    price_wad := price
    timestamp := ts
    newest_timestamp := nts
    first_wad := primary.price_wad
    second_wad := anchor.price_wad
    stale := stale
    deviation := !within
    err := none
  }

def blendPartial (primary : Reading) (isPrimarySlot : Bool) : Outcome :=
  {
    price_wad := 0#i128
    timestamp := primary.timestamp
    newest_timestamp := primary.newest_timestamp
    first_wad := if isPrimarySlot then primary.price_wad else 0#i128
    second_wad := if isPrimarySlot then 0#i128 else primary.price_wad
    stale := primary.stale
    deviation := true
    err := none
  }

def blendEmpty : Outcome :=
  {
    price_wad := 0#i128
    timestamp := 0#u64
    newest_timestamp := 0#u64
    first_wad := 0#i128
    second_wad := 0#i128
    stale := false
    deviation := false
    err := some .NoLastPrice
  }

/-- Model of `contracts/price-aggregator/src/engine.rs::Outcome::failure`. -/
def outcomeFailure (o : Outcome) (oracle : Option AssetOracleBand) : Option AggOracleError :=
  match o.err with
  | some e => some e
  | none =>
    match oracle with
    | none => some .OracleNotConfigured
    | some cfg =>
      if o.stale then some .PriceFeedStale
      else if o.deviation then some .UnsafePriceNotAllowed
      else if o.price_wad.val ≤ 0 then some .InvalidPrice
      else if o.price_wad.val < cfg.min_sanity_price_wad.val ∨
              o.price_wad.val > cfg.max_sanity_price_wad.val then some .SanityBoundViolated
      else none

theorem blendPartial_always_fails (r : Reading) (slot : Bool) (cfg : Option AssetOracleBand) :
    (outcomeFailure (blendPartial r slot) cfg).isSome = true := by
  cases cfg with
  | none => rfl
  | some c =>
    by_cases hs : r.stale <;> simp [outcomeFailure, blendPartial, hs]

theorem blendEmpty_always_fails (cfg : Option AssetOracleBand) :
    outcomeFailure blendEmpty cfg = some .NoLastPrice := rfl

/-- **Dual-leg staleness, market age-spread, spread-tolerance, and bracketing safety.**
For every two readings `primary, anchor`:
1. If either leg is stale OR both legs are `Market` with `|newest_ts₁ - newest_ts₂| > 3600`,
   `outcomeFailure` returns `some .PriceFeedStale`.
2. If `!withinToleranceBand` (including `≤ 0` price or overflow), `outcomeFailure` never
   returns `none` (returns `PriceFeedStale` or `UnsafePriceNotAllowed`).
3. Whenever `outcomeFailure` accepts (`= none`), both legs are fresh, market age spread is
   `≤ 3600`, `withinToleranceBand = true` (`0 < p₁, p₂`), `0 < price_wad`, `price_wad` is
   inside `[min_sanity, max_sanity]`, AND `min p₁ p₂ ≤ price_wad ≤ max p₁ p₂` unconditionally. -/
theorem blendTwo_safety (env : aeneas_oracle_shim.Env) (cfg : AssetOracleBand)
    (primary anchor : Reading) :
    blendTwo env cfg primary anchor ⦃ out =>
      ((primary.stale = true ∨ anchor.stale = true ∨
          (primary.nature = .market ∧ anchor.nature = .market ∧
           absDiffU64 primary.newest_timestamp anchor.newest_timestamp > maxLegAgeSpreadSeconds)) →
        outcomeFailure out (some cfg) = some .PriceFeedStale) ∧
      (outcomeFailure out (some cfg) = none →
        primary.stale = false ∧ anchor.stale = false ∧
        (primary.nature = .market ∧ anchor.nature = .market →
          absDiffU64 primary.newest_timestamp anchor.newest_timestamp ≤ maxLegAgeSpreadSeconds) ∧
        0 < primary.price_wad.val ∧ 0 < anchor.price_wad.val ∧
        0 < out.price_wad.val ∧
        cfg.min_sanity_price_wad.val ≤ out.price_wad.val ∧
        out.price_wad.val ≤ cfg.max_sanity_price_wad.val ∧
        min anchor.price_wad.val primary.price_wad.val ≤ out.price_wad.val ∧
        out.price_wad.val ≤ max anchor.price_wad.val primary.price_wad.val) ⦄ := by
  unfold blendTwo
  step with withinToleranceBand_spec env anchor.price_wad primary.price_wad cfg.tolerance as ⟨w, hw_neg, hw_pos⟩
  refine ⟨fun hst => ?_, fun hok => ?_⟩
  · have hst_true : (primary.stale || anchor.stale ||
        (decide (primary.nature = .market ∧ anchor.nature = .market) &&
          decide (absDiffU64 primary.newest_timestamp anchor.newest_timestamp > maxLegAgeSpreadSeconds))) = true := by
      rcases hst with h | h | ⟨hn1, hn2, hsp⟩
      · simp [h]
      · simp [h]
      · simp [hn1, hn2, hsp]
    simp only [outcomeFailure]
    rw [hst_true]
    rfl
  · simp only [outcomeFailure] at hok
    split at hok <;> try cases hok
    split at hok <;> try cases hok
    split at hok <;> try cases hok
    split at hok <;> try cases hok
    rename_i h_not_stale h_not_dev h_pos h_sanity
    have hw_true : w = true := by
      cases w <;> simp_all
    obtain ⟨ha_pos, hp_pos, _⟩ := hw_pos hw_true
    have hmid := midpointPriceOrZero_spec anchor.price_wad primary.price_wad
    have hfit : -2 ^ 127 ≤ anchor.price_wad.val + primary.price_wad.val ∧
        anchor.price_wad.val + primary.price_wad.val < 2 ^ 127 := by
      by_contra hnot
      have hz := hmid.2.1 hnot
      omega
    obtain ⟨_, hmin, hmax⟩ := hmid.2.2.1 hfit
    refine ⟨?_, ?_, ?_, hp_pos, ha_pos, by omega, by omega, by omega, hmin, hmax⟩
    · by_contra h; simp [h] at h_not_stale
    · by_contra h; simp [h] at h_not_stale
    · intro hn1 hn2
      by_contra hgt
      simp [hn1, hn2, show maxLegAgeSpreadSeconds < absDiffU64 primary.newest_timestamp anchor.newest_timestamp by omega]
        at h_not_stale

/-! ### `set_sanity_band` Tightening Monotonicity (`admin.rs` + `common/src/validation.rs`) -/

def maxReasonablePriceWad : Int := 1000000000 * 10 ^ 18
def minSanityBandBps : Int := 50
def maxSingleSourceSanityBandBps : Int := 1000
def maxLpSanityBandBps : Int := 8182

/-- Pure specification of `common/src/validation.rs::validate_sanity_bounds` and
`validate_{single_source,lp}_sanity_band`. -/
def validSanityBand (min_wad max_wad : Std.I128) (has_lp exempt_from_cap : Bool) : Prop :=
  0 < min_wad.val ∧
  min_wad.val < max_wad.val ∧
  max_wad.val ≤ maxReasonablePriceWad ∧
  (∃ half_bps : Int,
    IsFloor ((max_wad.val - min_wad.val) * 10000) (max_wad.val + min_wad.val) half_bps ∧
    minSanityBandBps ≤ half_bps) ∧
  (has_lp = true →
    ∃ band_bps : Int,
      IsCeil ((max_wad.val - min_wad.val) * 10000) (max_wad.val + min_wad.val) band_bps ∧
      band_bps ≤ maxLpSanityBandBps) ∧
  (has_lp = false ∧ exempt_from_cap = false →
    ∃ band_bps : Int,
      IsCeil ((max_wad.val - min_wad.val) * 10000) (max_wad.val + min_wad.val) band_bps ∧
      band_bps ≤ maxSingleSourceSanityBandBps)

/-- Model of `contracts/price-aggregator/src/admin.rs::set_sanity_band`. -/
def setSanityBand (oracle : AssetOracleBand) (min_wad max_wad : Std.I128)
    (hvalid : Decidable (validSanityBand min_wad max_wad oracle.has_lp_source oracle.exempt_from_band_cap)) :
    Except AggOracleError AssetOracleBand :=
  if min_wad.val < oracle.min_sanity_price_wad.val ∨ oracle.max_sanity_price_wad.val < max_wad.val then
    .error .SanityBandMustTighten
  else
    @ite _ (validSanityBand min_wad max_wad oracle.has_lp_source oracle.exempt_from_band_cap) hvalid
      (.ok { oracle with min_sanity_price_wad := min_wad, max_sanity_price_wad := max_wad })
      (.error .InvalidSanityBounds)

/-- **`set_sanity_band` tightening monotonicity.**
Every accepted `setSanityBand` strictly narrows or preserves `[min, max]`:
1. `old.min ≤ new.min < new.max ≤ old.max ≤ MAX_REASONABLE_PRICE_WAD` (ceiling never bypassed).
2. Any price accepted under the new band was already accepted under the old band.
3. Attempting to widen either end fails with `SanityBandMustTighten`. -/
theorem setSanityBand_tightens (oracle oracle' : AssetOracleBand) (min_wad max_wad : Std.I128)
    (hdec : Decidable (validSanityBand min_wad max_wad oracle.has_lp_source oracle.exempt_from_band_cap))
    (h : setSanityBand oracle min_wad max_wad hdec = .ok oracle') :
    oracle.min_sanity_price_wad.val ≤ oracle'.min_sanity_price_wad.val ∧
    oracle'.min_sanity_price_wad.val < oracle'.max_sanity_price_wad.val ∧
    oracle'.max_sanity_price_wad.val ≤ oracle.max_sanity_price_wad.val ∧
    oracle'.max_sanity_price_wad.val ≤ maxReasonablePriceWad ∧
    validSanityBand oracle'.min_sanity_price_wad oracle'.max_sanity_price_wad
      oracle'.has_lp_source oracle'.exempt_from_band_cap ∧
    (∀ p : Int,
      oracle'.min_sanity_price_wad.val ≤ p ∧ p ≤ oracle'.max_sanity_price_wad.val →
      oracle.min_sanity_price_wad.val ≤ p ∧ p ≤ oracle.max_sanity_price_wad.val) := by
  unfold setSanityBand at h
  split at h
  · cases h
  · rename_i htight
    split at h
    · rename_i hval
      simp only [Except.ok.injEq] at h
      subst h
      dsimp only
      refine ⟨by omega, hval.2.1, by omega, hval.2.2.1, hval, fun p hp => ⟨by omega, by omega⟩⟩
    · cases h

theorem setSanityBand_rejects_widening (oracle : AssetOracleBand) (min_wad max_wad : Std.I128)
    (hdec : Decidable (validSanityBand min_wad max_wad oracle.has_lp_source oracle.exempt_from_band_cap))
    (hwiden : min_wad.val < oracle.min_sanity_price_wad.val ∨ oracle.max_sanity_price_wad.val < max_wad.val) :
    setSanityBand oracle min_wad max_wad hdec = .error .SanityBandMustTighten := by
  unfold setSanityBand
  simp [hwiden]

/-! ## 4. `xoxno-oracle` `spread_free_cluster_size` Byzantine Median Safety -/

/-- Exact model of `contracts/xoxno-oracle/src/aggregation.rs::spread_free_cluster_size`. -/
def spreadFreeClusterSize (signerCount threshold : Nat) : Nat :=
  max ((signerCount - threshold) * 2 + 1) (threshold * 2 - 1)

/-- Insertion step matching `sorted_copy` (`contracts/xoxno-oracle/src/aggregation.rs:222-239`). -/
def insertSorted (x : Int) : List Int → List Int
  | [] => [x]
  | y :: ys => if x ≤ y then x :: y :: ys else y :: insertSorted x ys

/-- Insertion sort matching `sorted_copy`. -/
def insertionSort : List Int → List Int
  | [] => []
  | x :: xs => insertSorted x (insertionSort xs)

/-- Lower median matching `median_of` (`sorted[(len - 1) / 2]`). -/
def lowerMedian (xs : List Int) : Int :=
  (insertionSort xs)[(xs.length - 1) / 2]?.getD 0

theorem insertSorted_perm (x : Int) (xs : List Int) :
    List.Perm (insertSorted x xs) (x :: xs) := by
  induction xs with
  | nil => exact List.Perm.refl _
  | cons y ys ih =>
    unfold insertSorted
    by_cases h : x ≤ y
    · simp [h]
    · simp [h]
      exact (List.Perm.cons y ih).trans (List.Perm.swap x y ys)

theorem insertionSort_perm (xs : List Int) :
    List.Perm (insertionSort xs) xs := by
  induction xs with
  | nil => exact List.Perm.refl _
  | cons x xs ih =>
    unfold insertionSort
    exact (insertSorted_perm x (insertionSort xs)).trans (List.Perm.cons x ih)

private theorem insertSorted_sorted (x : Int) (xs : List Int) (h : xs.Pairwise (· ≤ ·)) :
    (insertSorted x xs).Pairwise (· ≤ ·) := by
  induction xs with
  | nil => simp [insertSorted]
  | cons y ys ih =>
    unfold insertSorted
    by_cases hxy : x ≤ y
    · simp only [hxy, ↓reduceIte, List.pairwise_cons]
      refine ⟨fun z hz => ?_, List.pairwise_cons.mp h⟩
      rcases List.mem_cons.mp hz with rfl | hz
      · exact hxy
      · exact le_trans hxy (List.pairwise_cons.mp h |>.1 z hz)
    · simp only [hxy, ↓reduceIte, List.pairwise_cons]
      have hy : ∀ z ∈ ys, y ≤ z := (List.pairwise_cons.mp h).1
      have hys : ys.Pairwise (· ≤ ·) := (List.pairwise_cons.mp h).2
      refine ⟨fun z hz => ?_, ih hys⟩
      have hmem := (insertSorted_perm x ys).mem_iff.mp hz
      rcases List.mem_cons.mp hmem with rfl | hzy
      · omega
      · exact hy z hzy

theorem insertionSort_sorted (xs : List Int) :
    (insertionSort xs).Pairwise (· ≤ ·) := by
  induction xs with
  | nil => simp [insertionSort]
  | cons x xs ih => exact insertSorted_sorted x (insertionSort xs) ih

private theorem pairwise_getElem_le {xs : List Int} (h : xs.Pairwise (· ≤ ·))
    {i j : Nat} (hi : i < xs.length) (hj : j < xs.length) (hij : i ≤ j) :
    xs[i] ≤ xs[j] := by
  induction xs generalizing i j with
  | nil => simp at hi
  | cons x xs ih =>
    rcases i with _ | i <;> rcases j with _ | j
    · exact le_refl _
    · have hj' : j < xs.length := by simp only [List.length_cons] at hj; omega
      exact (List.pairwise_cons.mp h).1 xs[j] (List.getElem_mem hj')
    · omega
    · exact ih (List.pairwise_cons.mp h).2 (by simpa using hi) (by simpa using hj) (by omega)

/-- Number of elements of `xs` satisfying `p` is invariant under permutation. -/
private theorem countP_perm {p : Int → Bool} {xs ys : List Int} (h : List.Perm xs ys) :
    xs.countP p = ys.countP p := h.countP_eq p

private theorem take_prefix_countP_le {xs : List Int} (k : Nat) (hk : k ≤ xs.length)
    (p : Int → Bool) :
    (xs.take k).countP p ≤ k := by
  have := List.countP_le_length (p := p) (l := xs.take k)
  simpa [List.length_take_of_le hk] using this

/-- **Byzantine lower-median safety (core list theorem).**
If `xs` is a permutation of `honest ++ malicious` with `honest ≠ []` and
`2 * malicious.length + 1 ≤ xs.length` (equivalently `malicious.length ≤ (xs.length - 1) / 2`),
then the lower median `lowerMedian xs` lies inside `[honest_min, honest_max]`:
`∀ h ∈ honest, ...` — specifically, there exist `h_lo ∈ honest` and `h_hi ∈ honest`
with `h_lo ≤ lowerMedian xs ≤ h_hi`, so `honest_min ≤ lowerMedian xs ≤ honest_max`. -/
theorem lowerMedian_byzantine_bounds (xs honest malicious : List Int)
    (hperm : List.Perm xs (honest ++ malicious))
    (_hne : honest ≠ [])
    (hbound : 2 * malicious.length + 1 ≤ xs.length) :
    ∃ h_lo ∈ honest, ∃ h_hi ∈ honest, h_lo ≤ lowerMedian xs ∧ lowerMedian xs ≤ h_hi := by
  set s := insertionSort xs
  have hs_perm : List.Perm s xs := insertionSort_perm xs
  have hs_sort : s.Pairwise (· ≤ ·) := insertionSort_sorted xs
  have hslen : s.length = xs.length := hs_perm.length_eq
  have hlen_pos : 0 < xs.length := by omega
  set idx := (xs.length - 1) / 2
  have hidx_lt : idx < s.length := by omega
  have hmed_eq : lowerMedian xs = s[idx] := by
    unfold lowerMedian
    simp only [s]
    rw [List.getElem?_eq_getElem (by simpa [s] using hidx_lt)]
    rfl
  rw [hmed_eq]
  have hperm_hm : List.Perm s (honest ++ malicious) := hs_perm.trans hperm
  -- 1. Lower bound: among `s.take (idx + 1)` (length `idx + 1 > malicious.length`),
  --    there must be at least one element of `honest`.
  have hlo_exists : ∃ h_lo ∈ honest, h_lo ≤ s[idx] := by
    by_contra hno
    push Not at hno
    -- If no honest element is ≤ s[idx], then every element in `s.take (idx + 1)`
    -- cannot come from `honest` (since all elements in `s.take (idx + 1)` are ≤ s[idx]),
    -- contradicting `idx + 1 > malicious.length`.
    -- We count how many elements of `s` are `≤ s[idx]` vs how many elements of `honest ++ malicious` are `≤ s[idx]`.
    have hcount_take : idx + 1 ≤ s.countP (fun z => decide (z ≤ s[idx])) := by
      have hsplit : s = s.take (idx + 1) ++ s.drop (idx + 1) := (List.take_append_drop (idx + 1) s).symm
      have hlen_take : (s.take (idx + 1)).length = idx + 1 := List.length_take_of_le (by omega)
      have hall : ∀ z ∈ s.take (idx + 1), decide (z ≤ s[idx]) = true := by
        intro z hz
        obtain ⟨k, hk, rfl⟩ := List.mem_iff_getElem.mp hz
        have hks : k < s.length := by
          rw [hlen_take] at hk; omega
        have hk_le : k ≤ idx := by
          rw [hlen_take] at hk; omega
        have hle := pairwise_getElem_le hs_sort hks hidx_lt hk_le
        simpa [List.getElem_take] using hle
      have hcp : (s.take (idx + 1)).countP (fun z => decide (z ≤ s[idx])) = idx + 1 := by
        rw [List.countP_eq_length.mpr hall, hlen_take]
      conv_rhs => arg 2; rw [hsplit]
      rw [List.countP_append, hcp]
      omega
    have hcount_hm : s.countP (fun z => decide (z ≤ s[idx])) ≤ malicious.length := by
      rw [countP_perm hperm_hm, List.countP_append]
      have h0 : honest.countP (fun z => decide (z ≤ s[idx])) = 0 := by
        rw [List.countP_eq_zero]
        intro z hmem
        simp only [decide_eq_true_eq]
        exact not_le_of_gt (hno z hmem)
      rw [h0, Nat.zero_add]
      exact List.countP_le_length
    omega
  -- 2. Upper bound: among `s.drop idx` (length `s.length - idx > malicious.length`),
  --    there must be at least one element of `honest`.
  have hhi_exists : ∃ h_hi ∈ honest, s[idx] ≤ h_hi := by
    by_contra hno
    push Not at hno
    have hcount_drop : s.length - idx ≤ s.countP (fun z => decide (s[idx] ≤ z)) := by
      have hsplit : s = s.take idx ++ s.drop idx := (List.take_append_drop idx s).symm
      have hlen_drop : (s.drop idx).length = s.length - idx := List.length_drop
      have hall : ∀ z ∈ s.drop idx, decide (s[idx] ≤ z) = true := by
        intro z hz
        obtain ⟨k, hk, rfl⟩ := List.mem_iff_getElem.mp hz
        have hks : idx + k < s.length := by
          rw [hlen_drop] at hk; omega
        have hle := pairwise_getElem_le hs_sort hidx_lt hks (by omega)
        simpa [List.getElem_drop] using hle
      have hcp : (s.drop idx).countP (fun z => decide (s[idx] ≤ z)) = s.length - idx := by
        rw [List.countP_eq_length.mpr hall, hlen_drop]
      conv_rhs => arg 2; rw [hsplit]
      rw [List.countP_append, hcp]
      omega
    have hcount_hm : s.countP (fun z => decide (s[idx] ≤ z)) ≤ malicious.length := by
      rw [countP_perm hperm_hm, List.countP_append]
      have h0 : honest.countP (fun z => decide (s[idx] ≤ z)) = 0 := by
        rw [List.countP_eq_zero]
        intro z hmem
        simp only [decide_eq_true_eq]
        exact not_le_of_gt (hno z hmem)
      rw [h0, Nat.zero_add]
      exact List.countP_le_length
    omega
  obtain ⟨h_lo, hlo_mem, hlo_le⟩ := hlo_exists
  obtain ⟨h_hi, hhi_mem, hhi_le⟩ := hhi_exists
  exact ⟨h_lo, hlo_mem, h_hi, hhi_mem, hlo_le, hhi_le⟩

/-- **`xoxno-oracle` `spread_free_cluster_size` Byzantine median safety.**
When a cluster `xs` of length `≥ spreadFreeClusterSize signerCount threshold`
contains `malicious.length < threshold` malicious submissions (and `1 ≤ threshold`),
`honest` is non-empty and `lowerMedian xs` cannot escape `[honest_min, honest_max]`.
Likewise, any `signerCount - threshold` absent/malicious submissions cannot move
the lower median outside `[honest_min, honest_max]`. -/
theorem spread_free_cluster_byzantine_safe (signerCount threshold : Nat)
    (hth : 1 ≤ threshold)
    (xs honest malicious : List Int)
    (hperm : List.Perm xs (honest ++ malicious))
    (hcluster : spreadFreeClusterSize signerCount threshold ≤ xs.length)
    (hmal : malicious.length < threshold) :
    honest ≠ [] ∧
    ∃ h_lo ∈ honest, ∃ h_hi ∈ honest, h_lo ≤ lowerMedian xs ∧ lowerMedian xs ≤ h_hi := by
  have hmin_bound : 2 * threshold - 1 ≤ spreadFreeClusterSize signerCount threshold := by
    unfold spreadFreeClusterSize; omega
  have h2m : 2 * malicious.length + 1 ≤ xs.length := by omega
  have hlen : xs.length = honest.length + malicious.length := by
    simpa [List.length_append] using hperm.length_eq
  have hne : honest ≠ [] := by
    intro heq; simp [heq] at hlen; omega
  exact ⟨hne, lowerMedian_byzantine_bounds xs honest malicious hperm hne h2m⟩

theorem spread_free_cluster_absent_safe (signerCount threshold : Nat)
    (xs honest malicious : List Int)
    (hperm : List.Perm xs (honest ++ malicious))
    (hcluster : spreadFreeClusterSize signerCount threshold ≤ xs.length)
    (hmal : malicious.length ≤ signerCount - threshold) :
    honest ≠ [] ∧
    ∃ h_lo ∈ honest, ∃ h_hi ∈ honest, h_lo ≤ lowerMedian xs ∧ lowerMedian xs ≤ h_hi := by
  have habs_bound : (signerCount - threshold) * 2 + 1 ≤ spreadFreeClusterSize signerCount threshold := by
    unfold spreadFreeClusterSize; omega
  have h2m : 2 * malicious.length + 1 ≤ xs.length := by omega
  have hlen : xs.length = honest.length + malicious.length := by
    simpa [List.length_append] using hperm.length_eq
  have hne : honest ≠ [] := by
    intro heq; simp [heq] at hlen; omega
  exact ⟨hne, lowerMedian_byzantine_bounds xs honest malicious hperm hne h2m⟩

private def bpsScaleI128 : Std.I128 := ⟨BitVec.ofInt 128 10000⟩

private theorem bpsScaleI128_val : bpsScaleI128.val = 10000 := by
  simp only [bpsScaleI128, IScalar.val]
  norm_num

/-- Model of `contracts/xoxno-oracle/src/aggregation.rs::within_spread`. -/
def withinSpread (lowest highest : Std.I128) (spreadBps : Std.U32) : Bool :=
  let bound : Int := 10000 + (spreadBps.val : Int)
  match I128.checked_mul highest bpsScaleI128,
        IScalar.tryMkOpt .I128 bound with
  | some sh, some b =>
    match I128.checked_mul lowest b with
    | some sl => decide (sh.val ≤ sl.val)
    | none => false
  | _, _ => false

set_option linter.constructorNameAsVariable false in
private theorem withinSpread_le (lowest highest : Std.I128) (spreadBps : Std.U32)
    (hspread : withinSpread lowest highest spreadBps = true) :
    highest.val * 10000 ≤ lowest.val * (10000 + (spreadBps.val : Int)) := by
  have hmul_hi := I128.checked_mul_bv_spec highest bpsScaleI128
  have htm := IScalar.tryMkOpt_eq .I128 (10000 + (spreadBps.val : Int))
  unfold withinSpread at hspread
  dsimp only at hspread
  cases hch : I128.checked_mul highest bpsScaleI128 with
  | none => rw [hch] at hspread; cases hspread
  | some sh =>
    cases hmk : IScalar.tryMkOpt .I128 (10000 + (spreadBps.val : Int)) with
    | none => rw [hch, hmk] at hspread; cases hspread
    | some b =>
      rw [hch, hmk] at hspread
      dsimp only at hspread
      have hmul_lo := I128.checked_mul_bv_spec lowest b
      cases hcl : I128.checked_mul lowest b with
      | none => rw [hcl] at hspread; cases hspread
      | some sl =>
        rw [hcl] at hspread
        dsimp only at hspread
        change core.num.checked_mul_IScalar highest bpsScaleI128 = some sh at hch
        change core.num.checked_mul_IScalar lowest b = some sl at hcl
        rw [hch] at hmul_hi
        rw [hmk] at htm
        rw [hcl] at hmul_lo
        have hdec : sh.val ≤ sl.val := of_decide_eq_true hspread
        rw [hmul_hi.2.2.1, bpsScaleI128_val, hmul_lo.2.2.1, htm.1] at hdec
        exact hdec

/-- **Fallback spread-check safety for small clusters (`threshold ≤ |xs| < spreadFreeClusterSize`).**
When fewer than `threshold` signers are malicious and `|xs| ≥ threshold`, at least one
honest submission `h ∈ honest` is in the cluster `xs`, so if `withinSpread` accepts,
`lowerMedian xs` is bounded within `spreadBps` of `h` (`lowest ≤ h, lowerMedian ≤ highest`
and `highest * 10000 ≤ lowest * (10000 + spreadBps)`). -/
theorem small_cluster_spread_bounded (threshold : Nat) (xs honest malicious : List Int)
    (hperm : List.Perm xs (honest ++ malicious))
    (hquorum : threshold ≤ xs.length) (hmal : malicious.length < threshold)
    (lowest highest : Std.I128) (spreadBps : Std.U32)
    (hbounds : ∀ z ∈ xs, lowest.val ≤ z ∧ z ≤ highest.val)
    (hspread : withinSpread lowest highest spreadBps = true) :
    ∃ h ∈ honest,
      lowest.val ≤ h ∧ h ≤ highest.val ∧
      lowest.val ≤ lowerMedian xs ∧ lowerMedian xs ≤ highest.val ∧
      highest.val * 10000 ≤ lowest.val * (10000 + (spreadBps.val : Int)) := by
  have hlen : xs.length = honest.length + malicious.length := by
    simpa [List.length_append] using hperm.length_eq
  have hne : honest ≠ [] := by
    intro heq; simp [heq] at hlen; omega
  obtain ⟨h, hh⟩ := List.exists_mem_of_ne_nil honest hne
  have hh_xs : h ∈ xs := hperm.mem_iff.mpr (List.mem_append.mpr (Or.inl hh))
  have hh_b := hbounds h hh_xs
  have hmed_xs : lowerMedian xs ∈ xs := by
    set s := insertionSort xs
    have hs_perm : List.Perm s xs := insertionSort_perm xs
    have hslen : s.length = xs.length := hs_perm.length_eq
    have hpos : 0 < s.length := by omega
    have hidx : (xs.length - 1) / 2 < s.length := by omega
    have hmed_eq : lowerMedian xs = s[(xs.length - 1) / 2] := by
      unfold lowerMedian
      simp [s, List.getElem?_eq_getElem hidx]
    rw [hmed_eq]
    exact hs_perm.mem_iff.mp (List.getElem_mem _)
  have hm_b := hbounds (lowerMedian xs) hmed_xs
  exact ⟨h, hh, hh_b.1, hh_b.2, hm_b.1, hm_b.2, withinSpread_le lowest highest spreadBps hspread⟩

end SorobanBridge.OracleHost

#assert_module_standard_axioms
