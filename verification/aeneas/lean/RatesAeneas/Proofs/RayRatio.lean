-- Specifications for `Ray::mul_ray_ratio` (#225).
import RatesAeneas.Proofs.HalfUpWrappers

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem ray_mul_ray_ratio_eq (env : Env) (x n d : Std.I128) :
    math.fp.Ray.mul_ray_ratio x env n d = math.fp_core.mul_div_half_up env x n d := by
  unfold math.fp.Ray.mul_ray_ratio; exact Std.bind_pure _

theorem ray_mul_ray_ratio_spec (env : Env) (x n d : Std.I128)
    (hx : 0 ≤ x.val) (hn : 0 ≤ n.val) (hd : 0 < d.val)
    (hfit : ∃ q : Int, IsHalfUp (x.val * n.val) d.val q ∧ q < 2^127) :
    math.fp.Ray.mul_ray_ratio x env n d ⦃ r => IsHalfUp (x.val * n.val) d.val r.val ⦄ := by
  rw [ray_mul_ray_ratio_eq]; exact mul_div_half_up_spec env x n d hx hn hd hfit

theorem ray_mul_ray_ratio_returns_iff (env : Env) (x n d : Std.I128) :
    (math.fp.Ray.mul_ray_ratio x env n d ⦃ _ => True ⦄) ↔
      (0 ≤ x.val ∧ 0 ≤ n.val ∧ 0 < d.val ∧
        ∃ q : Int, IsHalfUp (x.val * n.val) d.val q ∧ q < 2^127) := by
  rw [ray_mul_ray_ratio_eq]; exact mul_div_half_up_returns_iff env x n d

theorem ray_mul_ray_ratio_frac_spec (env : Env) (x n d : Std.I128)
    (hx : 0 ≤ x.val) (hn : 0 ≤ n.val) (hnd : n.val ≤ d.val) (hd : 0 < d.val) :
    math.fp.Ray.mul_ray_ratio x env n d ⦃ r =>
      IsHalfUp (x.val * n.val) d.val r.val ∧ 0 ≤ r.val ∧ r.val ≤ x.val ⦄ := by
  have hxb := SorobanLeanAeneas.ResultLemmas.i128_bounds x
  exact WP.spec_mono (ray_mul_ray_ratio_spec env x n d hx hn hd
    (halfUp_ratio_fits x.val n.val d.val hd hx hxb.2 hn hnd))
    fun _ hr => ⟨hr, IsHalfUp.le_of_ratio_le_one hd hx hn hnd hr⟩

end RatesAeneas.Proofs
