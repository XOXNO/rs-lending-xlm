import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Basic
import SorobanLeanAeneas.ResultLemmas
open Aeneas Aeneas.Std Result FixedPoint.Spec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (i128_bounds)
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
theorem mul_wad_ratio_floor_eq (env : Env) (x : math.fp.Ray) (n d : math.fp.Wad) :
    math.fp.Ray.mul_wad_ratio_floor x env n d = math.fp_core.mul_div_floor env x n d := by
  unfold math.fp.Ray.mul_wad_ratio_floor; simp
theorem apply_ratio_to_amount_floor_eq (env : Env) (n d : math.fp.Wad) (a : Std.I128) :
    math.fp.Wad.apply_ratio_to_amount_floor n env d a = math.fp_core.mul_div_floor env a n d := by
  unfold math.fp.Wad.apply_ratio_to_amount_floor; rfl
theorem from_fraction_ceil_eq (env : Env) (n d : math.fp.Wad) : math.fp.Bps.from_fraction_ceil env n d =
      math.fp_core.mul_div_ceil env n constants.production.shared.BPS d := by
  unfold math.fp.Bps.from_fraction_ceil; simp
theorem apply_to_ray_ceil_eq (env : Env) (b : math.fp.Bps) (v : math.fp.Ray) : math.fp.Bps.apply_to_ray_ceil b env v =
      math.fp_core.mul_div_ceil env v b constants.production.shared.BPS := by
  unfold math.fp.Bps.apply_to_ray_ceil; simp
export FixedPoint.Rounding (floor_ratio_fits floor_ratio_le ceil_ratio_le)
theorem mul_wad_ratio_floor_spec (env : Env) (x : math.fp.Ray) (n d : math.fp.Wad)
    (hd : d.val ≠ 0) (hfit : ∃ q : Int, IsFloor (x.val * n.val) d.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_wad_ratio_floor x env n d ⦃ r => IsFloor (x.val * n.val) d.val r.val ⦄ := by
  rw [mul_wad_ratio_floor_eq]; exact mul_div_floor_spec env x n d hd hfit
theorem mul_wad_ratio_floor_le (env : Env) (x : math.fp.Ray) (n d : math.fp.Wad)
    (hx : 0 ≤ x.val) (hn : 0 ≤ n.val) (hnd : n.val ≤ d.val) (hd : 0 < d.val) :
    math.fp.Ray.mul_wad_ratio_floor x env n d ⦃ r =>
      IsFloor (x.val * n.val) d.val r.val ∧ 0 ≤ r.val ∧ r.val ≤ x.val ⦄ := by
  obtain ⟨q, hq⟩ := isFloor_exists (x.val * n.val) d.val (by omega)
  have hb := floor_ratio_le _ _ _ hx hn hnd hd hq; have hxb := i128_bounds x
  exact WP.spec_mono (mul_wad_ratio_floor_spec env x n d (by omega) ⟨q, hq, by omega, by omega⟩)
    fun r hr => ⟨hr, floor_ratio_le _ _ _ hx hn hnd hd hr⟩
theorem apply_ratio_to_amount_floor_spec (env : Env) (n d : math.fp.Wad) (a : Std.I128)
    (hd : d.val ≠ 0) (hfit : ∃ q : Int, IsFloor (a.val * n.val) d.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Wad.apply_ratio_to_amount_floor n env d a ⦃ r => IsFloor (a.val * n.val) d.val r.val ⦄ := by
  rw [apply_ratio_to_amount_floor_eq]; exact mul_div_floor_spec env a n d hd hfit
theorem apply_ratio_to_amount_floor_le (env : Env) (n d : math.fp.Wad) (a : Std.I128)
    (ha : 0 ≤ a.val) (hn : 0 ≤ n.val) (hnd : n.val ≤ d.val) (hd : 0 < d.val) :
    math.fp.Wad.apply_ratio_to_amount_floor n env d a ⦃ r =>
      IsFloor (a.val * n.val) d.val r.val ∧ 0 ≤ r.val ∧ r.val ≤ a.val ⦄ := by
  obtain ⟨q, hq⟩ := isFloor_exists (a.val * n.val) d.val (by omega)
  have hb := floor_ratio_le _ _ _ ha hn hnd hd hq; have hab := i128_bounds a
  exact WP.spec_mono (apply_ratio_to_amount_floor_spec env n d a (by omega) ⟨q, hq, by omega, by omega⟩)
    fun r hr => ⟨hr, floor_ratio_le _ _ _ ha hn hnd hd hr⟩
theorem from_fraction_ceil_spec (env : Env) (n d : math.fp.Wad) (hd : d.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (n.val * 10^4) d.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Bps.from_fraction_ceil env n d ⦃ r => IsCeil (n.val * 10^4) d.val r.val ⦄ := by
  rw [from_fraction_ceil_eq]
  simpa [BPS_val] using mul_div_ceil_spec env n constants.production.shared.BPS d hd (by rwa [BPS_val])
theorem from_fraction_ceil_nonneg (env : Env) (n d : math.fp.Wad)
    (hn : 0 ≤ n.val) (hd : 0 < d.val) (hfit : n.val * 10^4 ≤ (2^127 - 1) * d.val) :
    math.fp.Bps.from_fraction_ceil env n d ⦃ r => IsCeil (n.val * 10^4) d.val r.val ∧ 0 ≤ r.val ⦄ := by
  obtain ⟨c, hc⟩ := isCeil_exists (n.val * 10^4) d.val (by omega)
  have hc' := (isCeil_pos hd).mp hc
  have hc0 : 0 ≤ c := by by_contra h; nlinarith [mul_le_mul_of_nonneg_right (show c ≤ -1 by omega) hd.le]
  have hcM : c < 2^127 := by by_contra h; nlinarith [mul_le_mul_of_nonneg_right (show (2^127 : Int) ≤ c by omega) hd.le]
  exact WP.spec_mono (from_fraction_ceil_spec env n d (by omega) ⟨c, hc, by omega, hcM⟩)
    fun r hr => ⟨hr, by rw [IsCeil.unique (by omega) hr hc]; exact hc0⟩
theorem apply_to_ray_ceil_spec (env : Env) (b : math.fp.Bps) (v : math.fp.Ray)
    (hfit : ∃ q : Int, IsCeil (v.val * b.val) (10^4) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Bps.apply_to_ray_ceil b env v ⦃ r => IsCeil (v.val * b.val) (10^4) r.val ⦄ := by
  rw [apply_to_ray_ceil_eq]
  simpa [BPS_val] using mul_div_ceil_spec env v b constants.production.shared.BPS
    (by rw [BPS_val]; norm_num) (by rwa [BPS_val])
theorem apply_to_ray_ceil_le (env : Env) (b : math.fp.Bps) (v : math.fp.Ray)
    (hv : 0 ≤ v.val) (hb : 0 ≤ b.val) (hbB : b.val ≤ 10^4) : math.fp.Bps.apply_to_ray_ceil b env v ⦃ r =>
      IsCeil (v.val * b.val) (10^4) r.val ∧ 0 ≤ r.val ∧ r.val ≤ v.val ⦄ := by
  obtain ⟨c, hc, hc0, hcv⟩ := ceil_ratio_le _ _ _ hv hb hbB (by norm_num)
  have hvb := i128_bounds v
  exact WP.spec_mono (apply_to_ray_ceil_spec env b v ⟨c, hc, by omega, by omega⟩) fun r hr => by
    have := IsCeil.unique (by norm_num) hr hc; exact ⟨hr, by omega, by omega⟩
end ControllerAeneas.Proofs
