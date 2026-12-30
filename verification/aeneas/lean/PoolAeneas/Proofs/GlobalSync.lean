import PoolAeneas.Proofs.Accrual

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

theorem min_u64_val (x y : Std.U64) : (core.cmp.impls.OrdU64.min x y).val = min x.val y.val := by
  simp only [core.cmp.impls.OrdU64.min]; split <;> rename_i h <;> simp only [UScalar.lt_equiv] at h <;> omega

theorem sat_sub_u64_val (x y : Std.U64) :
    (core.num.U64.saturating_sub x y).val = x.val - y.val := by
  have hx := x.hBounds; simp only [UScalarTy.numBits] at hx
  show (BitVec.ofNat 64 (max 0 (x.val - y.val))).toNat = x.val - y.val
  rw [BitVec.toNat_ofNat, Nat.zero_max]; exact Nat.mod_eq_of_lt (by omega)

structure AccrualDomain (c : market_cache.Cache) : Prop where
  model : RatesProofs.ValidRateModel c.params
  shares : SharesInv c
  bi_nonneg : 0 ≤ c.borrow_index.val
  bi_le : c.borrow_index.val ≤ 10^36
  si_pos : 0 < c.supply_index.val
  si_le : c.supply_index.val ≤ 10^36

def ChunkPost (c c' : market_cache.Cache) : Prop :=
  SharesInv c' ∧
  c.borrow_index.val ≤ c'.borrow_index.val ∧ c'.borrow_index.val ≤ 10^36 ∧
  c.supply_index.val ≤ c'.supply_index.val ∧ c'.supply_index.val ≤ 10^36 ∧
  ∃ sh : Int, 0 ≤ sh ∧ c'.revenue.val = c.revenue.val + sh ∧
    c'.supplied.val = c.supplied.val + sh ∧
    c' = { c with borrow_index := c'.borrow_index, supply_index := c'.supply_index,
                  revenue := c'.revenue, supplied := c'.supplied }

theorem ChunkPost.refl {c : market_cache.Cache} (hD : AccrualDomain c) : ChunkPost c c :=
  ⟨hD.shares, le_refl _, hD.bi_le, le_refl _, hD.si_le, 0, le_refl _, by omega, by omega, rfl⟩

theorem ChunkPost.trans {c c' c'' : market_cache.Cache} (h1 : ChunkPost c c') (h2 : ChunkPost c' c'') :
    ChunkPost c c'' := by
  obtain ⟨_, hb1, _, hs1, _, sh1, hsh1, hr1, hsu1, he1⟩ := h1
  obtain ⟨hinv, hb2, hbM, hs2, hsM, sh2, hsh2, hr2, hsu2, he2⟩ := h2
  exact ⟨hinv, by omega, hbM, by omega, hsM, sh1 + sh2, by omega, by omega, by omega, by rw [he2, he1]⟩

theorem AccrualDomain.of_chunk {c c' : market_cache.Cache} (hD : AccrualDomain c) (h : ChunkPost c c') :
    AccrualDomain c' := by
  obtain ⟨hinv, hb1, hbM, hs1, hsM, _, _, _, _, he⟩ := h
  have hpar : c'.params = c.params := by rw [he]
  have := hD.bi_nonneg; have := hD.si_pos
  exact ⟨hpar ▸ hD.model, hinv, by omega, hbM, by omega, hsM⟩

theorem accrue_chunk_spec (env : Env) (c : market_cache.Cache) (k : Std.U64)
    (hD : AccrualDomain c) (hk : k.val ≤ 31556926000) :
    interest.accrue_chunk env c k ⦃ y => ChunkPost c y.2 ⦄ := by
  obtain ⟨hp, hinv, hbi0, hbiM, hsi0, hsiM⟩ := hD
  unfold SharesInv at hinv
  unfold interest.accrue_chunk
  simp only [market_cache.Cache.impl.params, market_cache.Cache.impl.borrowed,
    market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrow_index,
    market_cache.Cache.impl.supply_index, bind_ok]
  step with accrue_step_spec env c.params c.borrowed c.supplied c.borrow_index c.supply_index k
    hp hinv.2.2 (by omega) hbi0 hbiM hsi0 hsiM (by omega) as ⟨st, h1, h2, h3, h4, h5, h6, _⟩
  simp only [market_cache.report.Cache.set_borrow_index, market_cache.report.Cache.set_supply_index, bind_ok]
  unfold market_cache.shares.Cache.accrue_revenue
  have hrb := i128_bounds c.revenue
  step with ray_checked_add_spec c.env c.revenue st.revenue_shares (by simp; omega) (by simp; omega) as ⟨r, hr⟩
  step with ray_checked_add_spec c.env c.supplied st.revenue_shares (by simp; omega) (by simp; omega) as ⟨r1, hr1⟩
  exact ⟨⟨by simp; omega, by simp; omega, by simp; omega⟩, by simpa using h1, by simpa using h2,
    by simpa using h3, by simpa using h4, st.revenue_shares.val, h5, by simpa using hr, by simpa using hr1, rfl⟩

theorem global_sync_loop_spec (env : Env) (Inv : Nat → market_cache.Cache → Prop)
    (hstep : ∀ (r : Nat) (k : Std.U64) (c : market_cache.Cache), Inv r c → 0 < r →
      k.val = min r 31556926000 →
      interest.accrue_chunk env c k ⦃ y => Inv (r - k.val) y.2 ⦄)
    (r : Std.U64) (c : market_cache.Cache) (vc : Bool) (h : Inv r.val c) :
    interest.global_sync_loop r env c vc ⦃ y => Inv 0 y.1 ⦄ := by
  unfold interest.global_sync_loop
  apply loop.spec_decr_nat (fun p => p.1.val) (fun p => Inv p.1.val p.2.1) _ _ (r, c, vc) _ h
  rintro ⟨r1, c1, v1⟩ hinv
  simp only [interest.global_sync_loop.body, core.num.nonzero.NonZero.new,
    core.num.nonzero.NonZero.get, bind_ok]
  by_cases h0 : r1.val = 0
  · simp only [h0, ↓reduceIte, WP.spec_ok]; simpa [h0] using hinv
  · simp only [h0, ↓reduceIte, lift, bind_ok, max_compound_delta_val]
    have hk : (core.cmp.impls.OrdU64.min r1 31556926000#u64).val = min r1.val 31556926000 := by
      rw [min_u64_val]; rfl
    step with hstep r1.val _ c1 hinv (by omega) hk as ⟨b, c2, hc2⟩
    rw [hk] at hc2
    cases b <;> simp only [Bool.false_eq_true, ↓reduceIte, bind_ok, WP.spec_ok] <;>
      rw [sat_sub_u64_val, hk] <;> exact ⟨hc2, by omega⟩

theorem elapsed_val (c : market_cache.Cache) :
    market_cache.Cache.elapsed_ms c = ok (core.num.U64.saturating_sub c.current_timestamp c.last_timestamp) := rfl

theorem global_sync_noop (env : Env) (c : market_cache.Cache)
    (h : c.current_timestamp.val ≤ c.last_timestamp.val) :
    interest.global_sync env c = ok c := by
  unfold interest.global_sync market_cache.Cache.needs_accrual
  simp only [elapsed_val, bind_ok]
  simp [show ¬ (core.num.U64.saturating_sub c.current_timestamp c.last_timestamp > 0#u64) by
    simp only [gt_iff_lt, UScalar.lt_equiv, sat_sub_u64_val]; simp; omega]

theorem global_sync_spec_of_inv (env : Env) (Inv : Nat → market_cache.Cache → Prop)
    (hstep : ∀ (r : Nat) (k : Std.U64) (c : market_cache.Cache), Inv r c → 0 < r →
      k.val = min r 31556926000 →
      interest.accrue_chunk env c k ⦃ y => Inv (r - k.val) y.2 ⦄)
    (c : market_cache.Cache) (h : Inv (c.current_timestamp.val - c.last_timestamp.val) c) :
    interest.global_sync env c ⦃ c' =>
      (c.current_timestamp.val ≤ c.last_timestamp.val ∧ c' = c) ∨
      (c.last_timestamp.val < c.current_timestamp.val ∧
        ∃ x, Inv 0 x ∧ c' = { x with last_timestamp := x.current_timestamp }) ⦄ := by
  by_cases h0 : c.current_timestamp.val ≤ c.last_timestamp.val
  · rw [global_sync_noop env c h0]; simp [h0]
  unfold interest.global_sync market_cache.Cache.needs_accrual
  simp only [elapsed_val, bind_ok,
    show core.num.U64.saturating_sub c.current_timestamp c.last_timestamp > 0#u64 by
      simp only [gt_iff_lt, UScalar.lt_equiv, sat_sub_u64_val]; simp; omega, decide_true, ↓reduceIte]
  step with global_sync_loop_spec env Inv hstep _ c false (by rw [sat_sub_u64_val]; exact h) as ⟨x, vc, hx⟩
  simp only [market_cache.Cache.mark_accrued, bind_ok]
  cases vc <;> simp only [Bool.false_eq_true, ↓reduceIte, market_cache.Cache.impl.hub_asset,
      events.emit_market_value_ceiling, bind_ok, WP.spec_ok] <;>
    exact Or.inr ⟨by omega, x, hx, rfl⟩

theorem global_sync_spec (env : Env) (c : market_cache.Cache) (hD : AccrualDomain c) :
    interest.global_sync env c ⦃ c' =>
      (c.current_timestamp.val ≤ c.last_timestamp.val ∧ c' = c) ∨
      (c.last_timestamp.val < c.current_timestamp.val ∧
        c'.last_timestamp = c.current_timestamp ∧
        ∃ x, ChunkPost c x ∧ AccrualDomain x ∧
          c' = { x with last_timestamp := x.current_timestamp }) ⦄ := by
  let Inv : Nat → market_cache.Cache → Prop := fun _ x => ChunkPost c x ∧ AccrualDomain x
  apply WP.spec_mono (global_sync_spec_of_inv env Inv
    (fun r k x ⟨hcx, hDx⟩ _ hk => WP.spec_mono (accrue_chunk_spec env x k hDx (by omega))
      (fun _ hy => ⟨hcx.trans hy, hDx.of_chunk hy⟩))
    c ⟨ChunkPost.refl hD, hD⟩)
  rintro c' (h | ⟨hlt, x, ⟨hx, hDx⟩, rfl⟩)
  · exact Or.inl h
  · have ⟨_, _, _, _, _, _, _, _, _, hxe⟩ := hx
    exact Or.inr ⟨hlt, by rw [hxe], x, hx, hDx, rfl⟩

end PoolAeneas.Proofs
