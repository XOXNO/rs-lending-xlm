import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

def ValueWithin (x i : Int) : Prop :=
  ∀ v, IsHalfUp (x * i) (10^27) v → v ≤ MaxMarketValue

def ValueCeil (c : market_cache.Cache) : Prop :=
  ValueWithin c.supplied.val c.supply_index.val ∧
  ValueWithin c.borrowed.val c.borrow_index.val

theorem ValueWithin.mono {x i x' i' : Int} (h : ValueWithin x i) (hle : x' * i' ≤ x * i) :
    ValueWithin x' i' := fun v' hv' => by
  obtain ⟨v, hv⟩ := IsHalfUp.exists (x * i) (10^27) (by norm_num)
  exact le_trans (IsHalfUp.mono (by norm_num) hle hv' hv) (h v hv)

theorem ValueWithin.of_entryFits {x i : Int} (h : EntryFits x i) : ValueWithin x i := by
  obtain ⟨_, v, hv, hle⟩ := h; intro v' hv'
  rw [IsHalfUp.unique (by norm_num) hv' hv]
  exact le_trans hle (by unfold MaxMarketEntry MaxMarketValue; norm_num)

theorem ValueCeil.of_le {c c' : market_cache.Cache} (h : ValueCeil c)
    (hs : c'.supplied.val * c'.supply_index.val ≤ c.supplied.val * c.supply_index.val)
    (hb : c'.borrowed.val * c'.borrow_index.val ≤ c.borrowed.val * c.borrow_index.val) :
    ValueCeil c' := ⟨h.1.mono hs, h.2.mono hb⟩

theorem ValueCeil.of_entry_guard (env : Env) (c : market_cache.Cache) (hinv : PoolInv c)
    (h : ∃ u, guards.require_within_entry_ceiling env c = ok u) : ValueCeil c := by
  have hsh := hinv.shares; unfold SharesInv at hsh
  have := hinv.si_lo; have := hinv.bi_lo
  obtain ⟨h1, h2⟩ := (require_within_entry_ceiling_spec env c (by omega) (by omega) hsh.2.2 (by omega)).mp h
  exact ⟨ValueWithin.of_entryFits h1, ValueWithin.of_entryFits h2⟩

theorem isFloor_le_halfUp {n q v : Int} (hq : IsFloor n (10^27) q) (hv : IsHalfUp n (10^27) v) : q ≤ v := by
  unfold IsFloor at hq; rw [ite_eq_left (by norm_num)] at hq; unfold IsHalfUp at hv
  by_contra hc; nlinarith

theorem isCeil_le_halfUp_succ {n q v : Int} (hq : IsCeil n (10^27) q) (hv : IsHalfUp n (10^27) v) : q ≤ v + 1 := by
  unfold IsCeil at hq; rw [ite_eq_left (by norm_num)] at hq; unfold IsHalfUp at hv
  by_contra hc; nlinarith

theorem ValueWithin.fits_half_up {x i p : Int} (h : ValueWithin x i) (hi : 0 ≤ i)
    (hp : p ≤ x) : ∃ q, IsHalfUp (p * i) (10^27) q ∧ q < 2^127 := by
  obtain ⟨q, hq⟩ := IsHalfUp.exists (p * i) (10^27) (by norm_num)
  have hle := (h.mono (Int.mul_le_mul_of_nonneg_right hp hi)) q hq
  exact ⟨q, hq, by unfold MaxMarketValue at hle; omega⟩

theorem ValueWithin.fits_floor {x i p : Int} (h : ValueWithin x i) (hi : 0 ≤ i)
    (hp : p ≤ x) : ∃ q, IsFloor (p * i) (10^27) q ∧ q < 2^127 := by
  obtain ⟨v, hv, hlt⟩ := h.fits_half_up hi hp
  obtain ⟨q, hq⟩ := exists_isFloor (p * i) (10^27) (by norm_num)
  exact ⟨q, hq, by have := isFloor_le_halfUp hq hv; omega⟩

theorem ValueWithin.fits_ceil {x i p : Int} (h : ValueWithin x i) (hi : 0 ≤ i)
    (hp : p ≤ x) : ∃ q, IsCeil (p * i) (10^27) q ∧ q < 2^127 := by
  obtain ⟨v, hv⟩ := IsHalfUp.exists (p * i) (10^27) (by norm_num)
  have hle := (h.mono (Int.mul_le_mul_of_nonneg_right hp hi)) v hv
  obtain ⟨q, hq⟩ := isCeil_exists (p * i) (10^27) (by norm_num)
  exact ⟨q, hq, by have := isCeil_le_halfUp_succ hq hv; unfold MaxMarketValue at hle; omega⟩

theorem ValueCeil.supply_value_fits {c : market_cache.Cache} (hV : ValueCeil c) :
    ∃ V : Int, IsHalfUp (c.supplied.val * c.supply_index.val) (10^27) V ∧ V < 2^127 := by
  obtain ⟨V, hVv⟩ := IsHalfUp.exists (c.supplied.val * c.supply_index.val) (10^27) (by norm_num)
  have hle := hV.1 V hVv; exact ⟨V, hVv, by unfold MaxMarketValue at hle; omega⟩

theorem ValueCeil.revenue_fits {c : market_cache.Cache} (hV : ValueCeil c)
    (hsh : SharesInv c) (hsi : 0 ≤ c.supply_index.val) :
    c.revenue.val * c.supply_index.val < 2^127 * 10^27 := by
  unfold SharesInv at hsh
  obtain ⟨V, hVv⟩ := IsHalfUp.exists (c.supplied.val * c.supply_index.val) (10^27) (by norm_num)
  have hle := hV.1 V hVv
  have hrs := Int.mul_le_mul_of_nonneg_right hsh.2.1 hsi
  unfold IsHalfUp at hVv; unfold MaxMarketValue at hle; nlinarith

theorem accrue_chunk_keeps_ceiling (env : Env) (c : market_cache.Cache) (k : Std.U64)
    (hD : AccrualDomain c) (hk : k.val ≤ 31556926000) (hV : ValueCeil c) :
    interest.accrue_chunk env c k ⦃ y => ChunkPost c y.2 ∧ ValueCeil y.2 ⦄ := by
  obtain ⟨hp, hinv, hbi0, hbiM, hsi0, hsiM⟩ := hD
  unfold SharesInv at hinv; unfold interest.accrue_chunk
  simp only [market_cache.Cache.impl.params, market_cache.Cache.impl.borrowed,
    market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrow_index,
    market_cache.Cache.impl.supply_index, bind_ok]
  step with accrue_step_spec env c.params c.borrowed c.supplied c.borrow_index c.supply_index k
    hp hinv.2.2 (by omega) hbi0 hbiM hsi0 hsiM (by omega)
    as ⟨st, h1, h2, h3, h4, h5, h6, od, nd, t, t', hod, hnd, ht, ht', htt', hrev, hint⟩
  simp only [market_cache.report.Cache.set_borrow_index, market_cache.report.Cache.set_supply_index, bind_ok]
  unfold market_cache.shares.Cache.accrue_revenue
  have hrb := i128_bounds c.revenue
  step with ray_checked_add_spec c.env c.revenue st.revenue_shares (by simp; omega) (by simp; omega) as ⟨r, hr⟩
  step with ray_checked_add_spec c.env c.supplied st.revenue_shares (by simp; omega) (by simp; omega) as ⟨r1, hr1⟩
  obtain ⟨t'', ht''⟩ := IsHalfUp.exists ((c.supplied.val + st.revenue_shares.val) * st.supply_index.val) (10^27) (by norm_num)
  have hboth := accrue_step_within_ceiling (hV.2 od hod) (hV.1 t ht) ht' ht'' hrev hint
  refine ⟨⟨⟨by simp; omega, by simp; omega, by simp; omega⟩, by simpa using h1, by simpa using h2,
    by simpa using h3, by simpa using h4, st.revenue_shares.val, h5, by simpa using hr,
    by simpa using hr1, rfl⟩,
    fun v hv => by rw [IsHalfUp.unique (by norm_num) (show IsHalfUp _ _ v by simpa [hr1] using hv) ht'']; exact hboth.2,
    fun v hv => by rw [IsHalfUp.unique (by norm_num) (show IsHalfUp _ _ v by simpa using hv) hnd]; exact hboth.1⟩

theorem global_sync_keeps_ceiling (env : Env) (c : market_cache.Cache) (hD : AccrualDomain c)
    (hV : ValueCeil c) :
    interest.global_sync env c ⦃ c' => ValueCeil c' ⦄ := by
  let Inv : Nat → market_cache.Cache → Prop := fun _ x => ChunkPost c x ∧ AccrualDomain x ∧ ValueCeil x
  apply WP.spec_mono (global_sync_spec_of_inv env Inv
    (fun r k x ⟨hcx, hDx, hVx⟩ _ hk => WP.spec_mono (accrue_chunk_keeps_ceiling env x k hDx (by omega) hVx)
      (fun _ ⟨hy, hVy⟩ => ⟨hcx.trans hy, hDx.of_chunk hy, hVy⟩))
    c ⟨ChunkPost.refl hD, hD, hV⟩)
  rintro c' (⟨_, rfl⟩ | ⟨_, x, ⟨_, _, hVx⟩, rfl⟩) <;> assumption

theorem synced_market_keeps_ceiling (env : Env) (k : types.pool.HubAssetKey)
    (c0 : market_cache.Cache) (hload : market_cache.Cache.load env k = ok c0)
    (hinv : PoolInv c0) (hp : RatesProofs.ValidRateModel c0.params) (hV : ValueCeil c0) :
    ops.synced_market env k ⦃ c => ValueCeil c ⦄ := by
  unfold ops.synced_market; rw [hload, bind_ok]
  exact global_sync_keeps_ceiling env c0 (AccrualDomain.of_poolInv hinv hp) hV

theorem supply_keeps_ceiling (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val)
      * 10^27) c.supply_index.val q ∧ q < 2^127)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (h : ops.supply.apply env entry = ok r) :
    ∃ c' : market_cache.Cache, r.2 = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' := by
  obtain ⟨_, _, m, c', _, _, _, _, _, _, _, _, hsnap, hinv', _, _, _, hceil⟩ :=
    supply_apply_spec env entry c hsync hinv hdec hA hfit r h
  exact ⟨c', hsnap, hinv', ValueCeil.of_entry_guard env c' hinv' hceil⟩

theorem borrow_keeps_ceiling (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    ValueCeil r.cache := by
  obtain ⟨_, _, _, _, m, _, _, _, _, _, _, _, hinv', _, _, _, _, hceil⟩ :=
    borrow_accounting_spec env entry c hsync hinv hdec hA r h
  exact ValueCeil.of_entry_guard env r.cache hinv' hceil

theorem strategy_keeps_ceiling (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hpar : ParamsOk c)
    (hA : action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.strategy.StrategyOutcome) (h : ops.strategy.accounting env action charge = ok r) :
    ValueCeil r.cache := by
  obtain ⟨_, _, _, _, _, _, m, _, _, _, _, _, _, _, hinv', _, _, _, _, hceil⟩ :=
    strategy_accounting_spec env action charge c hsync hinv hpar hA r h
  exact ValueCeil.of_entry_guard env r.cache hinv' hceil

theorem repay_keeps_ceiling (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsCeil (action.position.scaled_amount.val * c.borrow_index.val) (10^27) q ∧
      q < 2^127)
    (hV : ValueCeil c)
    (r : ops.repay.RepayOutcome) (h : ops.repay.accounting env action = ok r) :
    ValueCeil r.cache := by
  obtain ⟨_, _, _, _, _, _, hnle, _, _, _, _, _, _, _, hbor, _, hce⟩ :=
    repay_accounting_spec env action c hsync hinv hdec hfit r h
  have := hinv.bi_lo
  refine hV.of_le (by rw [show r.cache.supplied = c.supplied by rw [hce], show r.cache.supply_index = c.supply_index by rw [hce]]) ?_
  rw [show r.cache.borrow_index = c.borrow_index by rw [hce]]
  exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)

theorem withdraw_keeps_ceiling (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (hV : ValueCeil c)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r) :
    ValueCeil r.cache := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, ⟨s, _, _, hsle, hsup, _⟩, _, hce⟩ :=
    withdraw_accounting_spec env isl entry c hsync hinv hdec hfit r h
  have := hinv.si_lo
  refine hV.of_le ?_ (by rw [show r.cache.borrowed = c.borrowed by rw [hce], show r.cache.borrow_index = c.borrow_index by rw [hce]])
  rw [show r.cache.supply_index = c.supply_index by rw [hce]]
  exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)

theorem net_settle_keeps_ceiling (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfitS : ∃ q : Int, IsFloor (entry.supply_position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (hfitD : ∃ q : Int, IsCeil (entry.debt_position.scaled_amount.val * c.borrow_index.val)
      (10^27) q ∧ q < 2^127)
    (hV : ValueCeil c)
    (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (h : ops.net_settle.apply env entry = ok r) :
    ∃ c' : market_cache.Cache, r.2 = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' := by
  obtain ⟨_, _, _, _, _, _, hns, _, hnd, _, _, _, _, c', hsnap, hinv', _, hsup, hbor, hce⟩ :=
    net_settle_apply_spec env entry c hsync hinv hdec hfitS hfitD r h
  have := hinv.si_lo; have := hinv.bi_lo
  refine ⟨c', hsnap, hinv', hV.of_le ?_ ?_⟩
  · rw [show c'.supply_index = c.supply_index by rw [hce]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)
  · rw [show c'.borrow_index = c.borrow_index by rw [hce]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega)

theorem seize_keeps_ceiling (env : Env) (entry : types.pool.PoolSeizeEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.hub_asset = ok c)
    (hinv : PoolInv c) (hV : ValueCeil c)
    (r : types.pool.MarketStateSnapshot) (h : ops.seize.apply env entry = ok r) :
    ∃ c' : market_cache.Cache, r = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' := by
  obtain ⟨hp0, c', hsnap, hinv', _, hdep, hbor⟩ :=
    seize_apply_spec env entry c hsync hinv hV.supply_value_fits r h
  have hsh := hinv.shares; unfold SharesInv at hsh; have := hinv.bi_lo
  refine ⟨c', hsnap, hinv', ?_⟩
  cases hside : entry.side with
  | Deposit =>
    obtain ⟨_, hce⟩ := hdep hside
    exact hV.of_le (by rw [show c'.supplied = c.supplied by rw [hce], show c'.supply_index = c.supply_index by rw [hce]])
      (by rw [show c'.borrowed = c.borrowed by rw [hce], show c'.borrow_index = c.borrow_index by rw [hce]])
  | Borrow =>
    obtain ⟨hb, hsile, hce⟩ := hbor hside
    exact hV.of_le (by rw [show c'.supplied = c.supplied by rw [hce]]; exact Int.mul_le_mul_of_nonneg_left hsile (by omega))
      (by rw [show c'.borrow_index = c.borrow_index by rw [hce]]; exact Int.mul_le_mul_of_nonneg_right (by omega) (by omega))

theorem recapitalize_keeps_ceiling (env : Env) (k : types.pool.HubAssetKey) (amount : Std.I128)
    (c : market_cache.Cache) (hsync : ops.synced_market env k = ok c) (hinv : PoolInv c)
    (hV : ValueCeil c)
    (r : ops.recapitalize.RecapitalizationOutcome)
    (h : ops.recapitalize.accounting env k amount = ok r) :
    ValueCeil r.cache := by
  obtain ⟨_, _, _, _, _, _, hce, _⟩ := recapitalize_accounting_spec env k amount c hsync hinv r h
  exact hV.of_le (by rw [show r.cache.supplied = c.supplied by rw [hce], show r.cache.supply_index = c.supply_index by rw [hce]])
    (by rw [show r.cache.borrowed = c.borrowed by rw [hce], show r.cache.borrow_index = c.borrow_index by rw [hce]])

theorem revenue_keeps_ceiling (env : Env) (k : types.pool.HubAssetKey)
    (c : market_cache.Cache) (hsync : ops.synced_market env k = ok c) (hinv : PoolInv c)
    (hdec : c.params.asset_decimals.val ≤ 27)
    (hV : ValueCeil c)
    (r : ops.revenue.RevenueOutcome) (h : ops.revenue.accounting env k = ok r) :
    ValueCeil r.cache := by
  obtain ⟨T, c1, _, ⟨_, _, _, _, _, hz, hp⟩, h0, _, _, _, hce, _, _⟩ :=
    revenue_accounting_spec env k c hsync hinv hdec
      (hV.revenue_fits hinv.shares (by have := hinv.si_lo; omega)) r h
  have := hinv.si_lo
  have ⟨hsle, hsie, hbe, hbie⟩ : c1.supplied.val ≤ c.supplied.val ∧ c1.supply_index = c.supply_index ∧
      c1.borrowed = c.borrowed ∧ c1.borrow_index = c.borrow_index := by
    rcases lt_or_eq_of_le h0 with hpos | he
    · obtain ⟨burned, hb0, _, _, hsup, hc1e, _⟩ := hp hpos
      exact ⟨by omega, by rw [hc1e], by rw [hc1e], by rw [hc1e]⟩
    · rw [hz he.symm]; exact ⟨le_refl _, rfl, rfl, rfl⟩
  exact hV.of_le (by rw [show r.cache.supplied = c1.supplied by rw [hce],
      show r.cache.supply_index = c1.supply_index by rw [hce], hsie]; exact Int.mul_le_mul_of_nonneg_right hsle (by omega))
    (by rw [show r.cache.borrowed = c1.borrowed by rw [hce], show r.cache.borrow_index = c1.borrow_index by rw [hce], hbe, hbie])

theorem flash_finalize_keeps_ceiling (env : Env) (c : market_cache.Cache) (fee : Std.I128)
    (hinv : PoolInv c) (hfee : 0 ≤ fee.val) (hdec : c.params.asset_decimals.val < 27)
    (hA : fee.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hcash : c.cash.val + fee.val < 2^127)
    (c' : market_cache.Cache) (h : ops.flash.finalize env c fee = ok c') :
    PoolInv c' ∧ ValueCeil c' ∧ c'.cash.val = c.cash.val + fee.val := by
  unfold ops.flash.finalize at h
  obtain ⟨c1, hb, h⟩ := bind_eq_ok h; obtain ⟨u, hg, h⟩ := bind_eq_ok h
  rw [commit_eq, bind_ok] at h; simp only [events.emit_market_state, bind_ok, ok.injEq] at h; subst h
  obtain ⟨hsh, hcashv, s, hs0, hr, hsu, hce⟩ :=
    spec_ok_eq (book_fee_spec c fee hinv.shares hinv.si_pos hfee hdec hA hcash) hb
  have hinv1 : PoolInv c1 :=
    hinv.of_eq hsh (by rw [hcashv]; have := hinv.cash; omega) (by rw [hce]) (by rw [hce])
  exact ⟨hinv1, ValueCeil.of_entry_guard env c1 hinv1 ⟨u, hg⟩, hcashv⟩

theorem withdraw_keeps_ceiling_of_position_le (env : Env) (isl : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hpos : entry.action.position.scaled_amount.val ≤ c.supplied.val) (hV : ValueCeil c)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r) :
    ValueCeil r.cache :=
  withdraw_keeps_ceiling env isl entry c hsync hinv hdec
    (hV.1.fits_half_up (by have := hinv.si_lo; omega) hpos) hV r h

theorem repay_keeps_ceiling_of_position_le (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hpos : action.position.scaled_amount.val ≤ c.borrowed.val) (hV : ValueCeil c)
    (r : ops.repay.RepayOutcome) (h : ops.repay.accounting env action = ok r) :
    ValueCeil r.cache :=
  repay_keeps_ceiling env action c hsync hinv hdec
    (hV.2.fits_ceil (by have := hinv.bi_lo; omega) hpos) hV r h

theorem net_settle_keeps_ceiling_of_position_le (env : Env)
    (entry : types.pool.PoolNetSettleEntry) (c : market_cache.Cache)
    (hsync : ops.synced_market env entry.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hposS : entry.supply_position.scaled_amount.val ≤ c.supplied.val)
    (hposD : entry.debt_position.scaled_amount.val ≤ c.borrowed.val) (hV : ValueCeil c)
    (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (h : ops.net_settle.apply env entry = ok r) :
    ∃ c' : market_cache.Cache, r.2 = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' :=
  net_settle_keeps_ceiling env entry c hsync hinv hdec
    (hV.1.fits_floor (by have := hinv.si_lo; omega) hposS)
    (hV.2.fits_ceil (by have := hinv.bi_lo; omega) hposD) hV r h

end PoolAeneas.Proofs
