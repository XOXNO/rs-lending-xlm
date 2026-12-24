import PoolAeneas.Proofs.Withdrawal
import PoolAeneas.Proofs.GlobalSync
import PoolAeneas.Proofs.Cash
import PoolAeneas.Proofs.Guards
import PoolAeneas.Proofs.Flash

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

structure PoolInv (c : market_cache.Cache) : Prop where
  shares : SharesInv c
  cash : 0 ≤ c.cash.val
  si_lo : 10^24 ≤ c.supply_index.val
  si_hi : c.supply_index.val ≤ 10^36
  bi_lo : 10^27 ≤ c.borrow_index.val
  bi_hi : c.borrow_index.val ≤ 10^36

def ParamsOk (c : market_cache.Cache) : Prop :=
  c.params.asset_decimals.val ≤ 18 ∧ c.params.flashloan_fee.val ≤ 500

def indexOf (c : market_cache.Cache) : types.pool.MarketIndexRaw :=
  { borrow_index := c.borrow_index, supply_index := c.supply_index }

def snapOf (c : market_cache.Cache) : types.pool.MarketStateSnapshot :=
  { hub_asset := c.hub_asset, timestamp := c.current_timestamp,
    supply_index := c.supply_index, borrow_index := c.borrow_index, cash := c.cash,
    supplied := c.supplied, borrowed := c.borrowed, revenue := c.revenue }

theorem nonneg_of_ok (env : Env) (a : Std.I128) (u : Unit)
    (h : validation.require_nonneg_amount env a = ok u) : 0 ≤ a.val :=
  (require_nonneg_amount_iff env a).1 ⟨u, h⟩

theorem positive_of_ok (env : Env) (a : Std.I128) (u : Unit)
    (h : validation.require_positive_amount env a = ok u) : 0 < a.val := by
  unfold validation.require_positive_amount at h
  by_contra hc; simp [show ¬ (a > 0#i128) by simp [IScalar.lt_equiv]; omega, massert] at h

theorem massert_ok {b : Prop} [Decidable b] {u : Unit} (h : massert b = ok u) : b :=
  SorobanLeanAeneas.ResultLemmas.massert_eq_ok h

theorem commit_eq (c : market_cache.Cache) : market_cache.Cache.commit c = ok (snapOf c) := by
  simp [market_cache.Cache.commit, market_cache.report.Cache.snapshot, math.fp.Ray.raw,
    storage.write_state, types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    pool_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, core.clone.impls.CloneU32.clone, lift, snapOf]

theorem market_index_eq (c : market_cache.Cache) :
    market_cache.report.Cache.market_index c = ok (indexOf c) := by
  simp [market_cache.report.Cache.market_index, math.fp.Ray.raw, indexOf]

theorem position_mutation_eq (c : market_cache.Cache) (s : math.fp.Ray) (a : Std.I128) :
    market_cache.report.Cache.position_mutation c s a =
      ok { position := { scaled_amount := s }, market_index := indexOf c, actual_amount := a,
           asset_decimals := c.params.asset_decimals } := by
  simp [market_cache.report.Cache.position_mutation, math.fp.Ray.raw, market_index_eq]

theorem strategy_mutation_eq (c : market_cache.Cache) (s : math.fp.Ray) (a b : Std.I128) :
    market_cache.report.Cache.strategy_mutation c s a b =
      ok { position := { scaled_amount := s }, market_index := indexOf c, actual_amount := a,
           amount_received := b, asset_decimals := c.params.asset_decimals } := by
  simp [market_cache.report.Cache.strategy_mutation, math.fp.Ray.raw, market_index_eq]

theorem renewed_market_ok (env : Env) (k : types.pool.HubAssetKey) (c' : market_cache.Cache)
    (h : ops.renewed_market env k = ok c') : ops.synced_market env k = ok c' := by
  unfold ops.renewed_market at h; obtain ⟨_, _, h⟩ := bind_eq_ok h; exact h

theorem load_leg_ok (env : Env) (a : types.pool.PoolAction) (c' : market_cache.Cache)
    (p : math.fp.Ray) (h : ops.load_leg env a = ok (c', p)) :
    0 ≤ a.amount.val ∧ 0 ≤ a.position.scaled_amount.val ∧
      ops.synced_market env a.hub_asset = ok c' ∧ p = a.position.scaled_amount := by
  unfold ops.load_leg at h
  obtain ⟨u1, h1, h⟩ := bind_eq_ok h; obtain ⟨u2, h2, h⟩ := bind_eq_ok h; obtain ⟨c0, h3, h⟩ := bind_eq_ok h
  rw [ray_from_same] at h; simp only [bind_ok, ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
  exact ⟨nonneg_of_ok _ _ _ h1, nonneg_of_ok _ _ _ h2, h3, rfl⟩

theorem PoolInv.si_pos {c : market_cache.Cache} (h : PoolInv c) : 0 < c.supply_index.val := by
  have := h.si_lo; omega

theorem PoolInv.bi_pos {c : market_cache.Cache} (h : PoolInv c) : 0 < c.borrow_index.val := by
  have := h.bi_lo; omega

theorem PoolInv.of_eq {c c' : market_cache.Cache} (h : PoolInv c)
    (hs : SharesInv c') (hcash : 0 ≤ c'.cash.val)
    (hsi : c'.supply_index = c.supply_index) (hbi : c'.borrow_index = c.borrow_index) :
    PoolInv c' :=
  ⟨hs, hcash, hsi ▸ h.si_lo, hsi ▸ h.si_hi, hbi ▸ h.bi_lo, hbi ▸ h.bi_hi⟩

theorem sync_bind_ok {α : Type} {env : Env} {k : types.pool.HubAssetKey}
    {c : market_cache.Cache} (hsync : ops.synced_market env k = ok c)
    {cont : market_cache.Cache → Result α} {r : α}
    (h : (do let c0 ← ops.synced_market env k; cont c0) = ok r) : cont c = ok r := by
  obtain ⟨c0, hs0, hcont⟩ := bind_eq_ok h
  rw [hsync] at hs0; simp only [ok.injEq] at hs0; subst hs0; exact hcont

theorem renew_bind_ok {α : Type} {env : Env} {k : types.pool.HubAssetKey}
    {c : market_cache.Cache} (hsync : ops.synced_market env k = ok c)
    {cont : market_cache.Cache → Result α} {r : α}
    (h : (do let c0 ← ops.renewed_market env k; cont c0) = ok r) : cont c = ok r := by
  obtain ⟨c0, hs0, hcont⟩ := bind_eq_ok h
  have hs0' := renewed_market_ok env k c0 hs0
  rw [hsync] at hs0'; simp only [ok.injEq] at hs0'; subst hs0'; exact hcont

theorem load_bind_ok {α : Type} {env : Env} {a : types.pool.PoolAction}
    {c : market_cache.Cache} (hsync : ops.synced_market env a.hub_asset = ok c)
    {cont : market_cache.Cache → math.fp.Ray → Result α} {r : α}
    (h : (do let (c0, p0) ← ops.load_leg env a; cont c0 p0) = ok r) :
    0 ≤ a.amount.val ∧ 0 ≤ a.position.scaled_amount.val ∧
      cont c a.position.scaled_amount = ok r := by
  obtain ⟨⟨c0, p0⟩, hl, hcont⟩ := bind_eq_ok h
  obtain ⟨hamt, hpos, hs0, rfl⟩ := load_leg_ok env _ _ _ hl
  rw [hsync] at hs0; simp only [ok.injEq] at hs0; subst hs0
  exact ⟨hamt, hpos, hcont⟩

theorem require_within_entry_ceiling_of_cash (env : Env) {c c' : market_cache.Cache}
    (hc : c' = { c with cash := c'.cash }) :
    guards.require_within_entry_ceiling env c' = guards.require_within_entry_ceiling env c :=
  require_within_entry_ceiling_congr env c c' (by rw [hc]) (by rw [hc]) (by rw [hc]) (by rw [hc])

private theorem isFloor_zero_eq {d q : Int} (hd : 0 < d) (hq : IsFloor 0 d q) : q = 0 :=
  IsFloor.unique (by omega) hq (by unfold IsFloor; rw [ite_eq_left hd]; constructor <;> nlinarith)

private theorem isCeil_zero_eq {d q : Int} (hd : 0 < d) (hq : IsCeil 0 d q) : q = 0 :=
  IsCeil.unique (by omega) hq (by unfold IsCeil; rw [ite_eq_left hd]; constructor <;> nlinarith)

theorem supply_apply_spec (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val)
      * 10^27) c.supply_index.val q ∧ q < 2^127)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (h : ops.supply.apply env entry = ok r) :
    0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val ∧
    ∃ (minted : Int) (c' : market_cache.Cache),
      IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.supply_index.val minted ∧
      0 ≤ minted ∧ (0 < entry.action.amount.val → 0 < minted) ∧
      (entry.action.amount.val = 0 → minted = 0) ∧
      r.1.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted ∧
      r.1.actual_amount = entry.action.amount ∧
      r.1.market_index = indexOf c ∧ r.1.asset_decimals = c.params.asset_decimals ∧
      r.2 = snapOf c' ∧ PoolInv c' ∧
      c'.supplied.val = c.supplied.val + minted ∧
      c'.cash.val = c.cash.val + entry.action.amount.val ∧
      c' = { c with supplied := c'.supplied, cash := c'.cash } ∧
      (∃ u, guards.require_within_entry_ceiling env c' = ok u) := by
  unfold ops.supply.apply at h
  obtain ⟨hamt, hpos, h⟩ := load_bind_ok hsync h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨m, hm, h⟩ := bind_eq_ok h
  obtain ⟨_, hif, h⟩ := bind_eq_ok h; obtain ⟨p1, hp1, h⟩ := bind_eq_ok h
  obtain ⟨c1, hc1, h⟩ := bind_eq_ok h; obtain ⟨uc, hceil, h⟩ := bind_eq_ok h
  obtain ⟨c2, hc2, h⟩ := bind_eq_ok h
  rw [commit_eq, bind_ok, position_mutation_eq, bind_ok, ok.injEq] at h; subst h
  obtain ⟨q, hq, hqlt⟩ := hfit
  have hq0 : 0 ≤ q := IsFloor.nonneg hinv.si_pos (by positivity) hq
  unfold market_cache.scale.Cache.calculate_scaled_supply at hm
  have hmv := spec_ok_eq (calculate_scaled_supply_spec c.env entry.action.amount
    c.params.asset_decimals c.supply_index (by omega) hinv.si_pos
    ⟨le_trans (by norm_num) (by positivity : (0 : Int) ≤ _), hA⟩
    ⟨q, hq, by omega, hqlt⟩) hm
  have hmq : m.val = q := IsFloor.unique (by have := hinv.si_pos; omega) hmv hq
  have hm0 : 0 ≤ m.val := by omega
  have hmpos : 0 < entry.action.amount.val → 0 < m.val := fun hpos' => by
    split at hif
    · rename_i he; simp [he] at hpos'
    · obtain ⟨_, hr, hif⟩ := bind_eq_ok hif
      simp only [math.fp.Ray.raw, ok.injEq] at hr; subst hr
      simpa [IScalar.lt_equiv] using massert_ok hif
  have hmz : entry.action.amount.val = 0 → m.val = 0 := fun h0 => by
    rw [h0] at hmv; simp only [zero_mul] at hmv; exact isFloor_zero_eq hinv.si_pos hmv
  obtain ⟨hsh1, hsup1, hc1e⟩ := mint_supply_preserves c c1 m hinv.shares hm0 hc1
  obtain ⟨hcash2, hc2e⟩ := (credit_cash_spec c1 _).2 c2 hc2
  have hcash2' : c2.cash.val = c.cash.val + entry.action.amount.val := by rw [hcash2, hc1e]
  have hc2full : c2 = { c with supplied := c2.supplied, cash := c2.cash } := by rw [hc2e, hc1e]
  have hpar : c2.params = c.params := by rw [hc2full]
  have hceil2 : guards.require_within_entry_ceiling env c2 = ok uc := by
    rwa [require_within_entry_ceiling_of_cash env hc2e]
  refine ⟨hamt, hpos, m.val, c2, hmv, hm0, hmpos, hmz, ray_checked_add_eq_ok _ _ _ _ hp1, rfl,
    by unfold indexOf; rw [hc2full], by simp [hpar], rfl, ?_, by rw [hc2e]; simpa using hsup1,
    hcash2', hc2full, ⟨uc, hceil2⟩⟩
  exact hinv.of_eq (by rw [hc2e]; exact hsh1) (by rw [hcash2']; have := hinv.cash; omega)
    (by rw [hc2full]) (by rw [hc2full])

theorem ceil_le_of_index_ge_ray {A bi q : Int} (hA : 0 ≤ A) (hbi : 10^27 ≤ bi)
    (hq : IsCeil (A * 10^27) bi q) : 0 ≤ q ∧ q ≤ A := by
  unfold IsCeil at hq; rw [ite_eq_left (by omega)] at hq
  exact ⟨by nlinarith, by by_contra hc; nlinarith [mul_le_mul_of_nonneg_right (by omega : A + 1 ≤ q) (by omega : 0 ≤ bi)]⟩

theorem mint_debt_ok (env : Env) (c : market_cache.Cache) (pos amount : Std.I128)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (c1 : market_cache.Cache) (p1 : math.fp.Ray)
    (h : ops.borrow.mint_debt env c pos amount = ok (c1, p1)) :
    0 < amount.val ∧ amount.val ≤ c.cash.val ∧
    (∃ u, guards.require_liquidation_buffer env c amount = ok u) ∧
    ∃ minted : Int,
      IsCeil (amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.borrow_index.val minted ∧
      0 < minted ∧ minted ≤ amount.val * 10^(27 - c.params.asset_decimals.val) ∧
      p1.val = pos.val + minted ∧
      SharesInv c1 ∧ c1.borrowed.val = c.borrowed.val + minted ∧
      c1 = { c with borrowed := c1.borrowed } ∧
      (∃ u, guards.require_utilization_below_max env c1 = ok u) ∧
      (∃ u, guards.require_within_entry_ceiling env c1 = ok u) := by
  unfold ops.borrow.mint_debt at h
  obtain ⟨u1, h1, h⟩ := bind_eq_ok h; obtain ⟨u2, h2, h⟩ := bind_eq_ok h
  obtain ⟨u3, h3, h⟩ := bind_eq_ok h; obtain ⟨m, hm, h⟩ := bind_eq_ok h
  obtain ⟨i, hi, h⟩ := bind_eq_ok h; obtain ⟨u4, h4, h⟩ := bind_eq_ok h
  obtain ⟨q1, hq1, h⟩ := bind_eq_ok h; obtain ⟨c2, hc2, h⟩ := bind_eq_ok h
  obtain ⟨u6, h6, h⟩ := bind_eq_ok h; obtain ⟨u5, h5, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
  have hpos := positive_of_ok _ _ _ h1
  simp only [math.fp.Ray.raw, ok.injEq] at hi; subst hi
  have hmpos : 0 < m.val := by simpa [IScalar.lt_equiv] using massert_ok h4
  have hA0 : 0 ≤ amount.val * 10^(27 - c.params.asset_decimals.val) := by positivity
  obtain ⟨q, hq⟩ := isCeil_exists (amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
    c.borrow_index.val hinv.bi_pos
  have hqb := ceil_le_of_index_ge_ray hA0 hinv.bi_lo hq
  unfold market_cache.scale.Cache.calculate_scaled_borrow at hm
  have hmv := spec_ok_eq (calculate_scaled_borrow_spec c.env amount c.params.asset_decimals
    c.borrow_index (by omega) (by have := hinv.bi_pos; omega) ⟨by omega, hA⟩
    ⟨q, hq, by omega, by omega⟩) hm
  have hmq : m.val = q := IsCeil.unique (by have := hinv.bi_pos; omega) hmv hq
  obtain ⟨hsh, hbor, hce⟩ := mint_debt_preserves c c2 m hinv.shares (by omega) hc2
  exact ⟨hpos, (require_reserves_iff c amount).1 ⟨u2, h2⟩, ⟨u3, h3⟩, m.val, hmv, hmpos, by omega,
    ray_checked_add_eq_ok _ _ _ _ hq1, hsh, hbor, hce, ⟨u5, h5⟩, ⟨u6, h6⟩⟩

theorem borrow_accounting_spec (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    0 < entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val ∧
    entry.action.amount.val ≤ c.cash.val ∧
    (∃ u, guards.require_liquidation_buffer env c entry.action.amount = ok u) ∧
    ∃ minted : Int,
      IsCeil (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
        c.borrow_index.val minted ∧ 0 < minted ∧
      r.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted ∧
      r.mutation.actual_amount = entry.action.amount ∧
      r.mutation.market_index = indexOf c ∧ r.mutation.asset_decimals = c.params.asset_decimals ∧
      r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
      r.cache.borrowed.val = c.borrowed.val + minted ∧
      r.cache.cash.val = c.cash.val - entry.action.amount.val ∧
      r.cache = { c with borrowed := r.cache.borrowed, cash := r.cache.cash } ∧
      (∃ u, guards.require_utilization_below_max env { c with borrowed := r.cache.borrowed }
        = ok u) ∧
      (∃ u, guards.require_within_entry_ceiling env r.cache = ok u) := by
  unfold ops.borrow.accounting at h
  obtain ⟨hamt, hpos, h⟩ := load_bind_ok hsync h
  obtain ⟨⟨c1, p1⟩, hmd, h⟩ := bind_eq_ok h; obtain ⟨c2, hc2, h⟩ := bind_eq_ok h
  rw [commit_eq, bind_ok, position_mutation_eq, bind_ok, ok.injEq] at h; subst h
  obtain ⟨hpos', hres, hbuf, minted, hmc, hm0, _, hp1, hsh1, hbor1, hc1e, hutil, ⟨uc, hceil⟩⟩ :=
    mint_debt_ok env c _ _ hinv hdec hA c1 p1 hmd
  obtain ⟨hcash2, _, hc2e⟩ := (debit_cash_spec c1 _).2 c2 hc2
  have hbor2 : c2.borrowed = c1.borrowed := by rw [hc2e]
  have hc2full : c2 = { c with borrowed := c2.borrowed, cash := c2.cash } := by rw [hbor2, hc2e, hc1e]
  have hpar : c2.params = c.params := by rw [hc2full]
  have hceil2 : guards.require_within_entry_ceiling env c2 = ok uc := by
    rwa [require_within_entry_ceiling_of_cash env hc2e]
  refine ⟨hpos', hpos, hres, hbuf, minted, hmc, hm0, hp1, rfl,
    by unfold indexOf; rw [hc2full], by simp [hpar], rfl, ?_,
    by rw [hbor2]; exact hbor1, by rw [hcash2, hc1e], hc2full,
    by rw [hbor2, ← hc1e]; exact hutil, ⟨uc, hceil2⟩⟩
  exact hinv.of_eq (by rw [hc2e]; exact hsh1) (by rw [hcash2, hc1e]; simp; omega)
    (by rw [hc2full]) (by rw [hc2full])

theorem sub_unwrap_eq_ok {C : Type} (inst : core.ops.function.FnOnce C Unit Std.I128)
    (cl : C) (hf : ∀ v, inst.call_once cl () ≠ ok v) (a b n : Std.I128) (o : Option Std.I128)
    (ho : lift (I128.checked_sub a b) = ok o)
    (h : core.option.Option.unwrap_or_else inst o cl = ok n) : n.val = a.val - b.val := by
  simp only [lift, ok.injEq] at ho; subst ho
  exact SorobanLeanAeneas.ResultLemmas.unwrap_or_else_checked_sub_eq_ok (fun _ => rfl) hf h

theorem repay_accounting_spec (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsCeil (action.position.scaled_amount.val * c.borrow_index.val) (10^27) q ∧
      q < 2^127)
    (r : ops.repay.RepayOutcome) (h : ops.repay.accounting env action = ok r) :
    0 ≤ action.amount.val ∧ 0 ≤ action.position.scaled_amount.val ∧
    0 ≤ r.mutation.actual_amount.val ∧ r.mutation.actual_amount.val ≤ action.amount.val ∧
    r.overpayment.val = action.amount.val - r.mutation.actual_amount.val ∧
    0 ≤ r.mutation.position.scaled_amount.val ∧
    r.mutation.position.scaled_amount.val ≤ action.position.scaled_amount.val ∧
    (∀ D : Int, IsCeil (action.position.scaled_amount.val * c.borrow_index.val)
        (10^27 * 10^(27 - c.params.asset_decimals.val)) D →
      (D ≤ action.amount.val → r.mutation.position.scaled_amount.val = 0 ∧
        r.mutation.actual_amount.val = D) ∧
      (action.amount.val < D → r.mutation.actual_amount = action.amount ∧
        IsFloor (action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
          c.borrow_index.val
          (action.position.scaled_amount.val - r.mutation.position.scaled_amount.val))) ∧
    (0 < action.amount.val → 0 < action.position.scaled_amount.val →
      r.mutation.position.scaled_amount.val < action.position.scaled_amount.val) ∧
    (¬ (0 < action.amount.val ∧ 0 < action.position.scaled_amount.val) →
      r.mutation.position.scaled_amount = action.position.scaled_amount) ∧
    r.mutation.market_index = indexOf c ∧ r.mutation.asset_decimals = c.params.asset_decimals ∧
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    r.cache.borrowed.val = c.borrowed.val -
      (action.position.scaled_amount.val - r.mutation.position.scaled_amount.val) ∧
    r.cache.cash.val = c.cash.val + r.mutation.actual_amount.val ∧
    r.cache = { c with borrowed := r.cache.borrowed, cash := r.cache.cash } := by
  unfold ops.repay.accounting at h
  obtain ⟨hamt, hpos, h⟩ := load_bind_ok hsync h
  obtain ⟨⟨bu, ov⟩, hrr, h⟩ := bind_eq_ok h; obtain ⟨o, ho, h⟩ := bind_eq_ok h
  obtain ⟨net, hnet, h⟩ := bind_eq_ok h; obtain ⟨_, hif, h⟩ := bind_eq_ok h
  obtain ⟨p1, hp1, h⟩ := bind_eq_ok h; obtain ⟨c1, hc1, h⟩ := bind_eq_ok h
  obtain ⟨c2, hc2, h⟩ := bind_eq_ok h
  rw [commit_eq, bind_ok, position_mutation_eq, bind_ok, ok.injEq] at h; subst h
  have hnetv := sub_unwrap_eq_ok _ _ (by intro v; simp [
    ops.repay.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]) _ _ _ _ ho hnet
  obtain ⟨q, hq, hqlt⟩ := hfit
  have hpi : 0 ≤ action.position.scaled_amount.val * c.borrow_index.val := by have := hinv.bi_pos; positivity
  have hq0 : 0 ≤ q := by unfold IsCeil at hq; rw [ite_eq_left (by norm_num)] at hq; nlinarith
  unfold market_cache.scale.Cache.resolve_repay at hrr
  have hspec := spec_ok_eq (resolve_repay_spec c.env action.amount action.position.scaled_amount
    c.borrow_index c.params.asset_decimals (by omega) hinv.bi_pos hpos hamt ⟨q, hq, by omega, hqlt⟩) hrr
  simp only at hspec
  obtain ⟨D, hD⟩ := isCeil_exists (action.position.scaled_amount.val * c.borrow_index.val)
    (10^27 * 10^(27 - c.params.asset_decimals.val)) (by positivity)
  have hD0 : 0 ≤ D := by have hDc := hD; unfold IsCeil at hDc; rw [ite_eq_left (by positivity)] at hDc; nlinarith
  obtain ⟨hfull, hpart⟩ := hspec D hD
  have hp1v := (ray_checked_sub_eq_ok _ _ _ _ hp1).2.2.2
  obtain ⟨hsh1, _, _, hbor1, hc1e⟩ := burn_debt_preserves c c1 bu hinv.shares hc1
  obtain ⟨hcash2, hc2e⟩ := (credit_cash_spec c1 _).2 c2 hc2
  have hnet0 : 0 ≤ net.val := ((credit_cash_spec c1 _).1.mp ⟨c2, hc2⟩).1
  have hbpos : net.val ≠ 0 → 0 < bu.val := fun hn => by
    simp only [show ¬ (net = 0#i128) from fun he => hn (by simp [he]), ↓reduceIte] at hif
    obtain ⟨_, hr, hif⟩ := bind_eq_ok hif
    simp only [math.fp.Ray.raw, ok.injEq] at hr; subst hr
    simpa [IScalar.lt_equiv] using massert_ok hif
  have hbor2 : c2.borrowed = c1.borrowed := by rw [hc2e]
  have hc2full : c2 = { c with borrowed := c2.borrowed, cash := c2.cash } := by rw [hbor2, hc2e, hc1e]
  have hpar : c2.params = c.params := by rw [hc2full]
  have key : (D ≤ action.amount.val → bu = action.position.scaled_amount ∧ net.val = D) ∧
      (action.amount.val < D → net.val = action.amount.val ∧
        IsFloor (action.amount.val * 10^(27 - c.params.asset_decimals.val) * 10^27)
          c.borrow_index.val bu.val ∧ 0 ≤ bu.val ∧ bu.val < action.position.scaled_amount.val) :=
    ⟨fun hle => by obtain ⟨hb, hov, _⟩ := hfull hle; exact ⟨hb, by omega⟩,
     fun hlt => by obtain ⟨hov, hfl, hb0, hblt⟩ := hpart hlt; exact ⟨by omega, hfl, hb0, hblt⟩⟩
  have hbu : 0 ≤ bu.val ∧ bu.val ≤ action.position.scaled_amount.val := by
    by_cases hle : D ≤ action.amount.val <;> [rw [(key.1 hle).1]; have := key.2 (by omega)] <;> omega
  have hnetle : net.val ≤ action.amount.val := by
    by_cases hle : D ≤ action.amount.val <;> [have := (key.1 hle).2; have := (key.2 (by omega)).1] <;> omega
  refine ⟨hamt, hpos, hnet0, hnetle, by simp; omega, by rw [hp1v]; omega, by rw [hp1v]; omega, ?_, ?_, ?_,
    by unfold indexOf; rw [hc2full], by simp [hpar], rfl,
    hinv.of_eq (by rw [hc2e]; exact hsh1) (by rw [hcash2, hc1e]; simp; have := hinv.cash; omega)
      (by rw [hc2full]) (by rw [hc2full]),
    by rw [hbor2, hbor1, hp1v]; ring, by rw [hcash2, hc1e], hc2full⟩
  · intro D' hD'; cases IsCeil.unique (by positivity) hD' hD
    refine ⟨fun hle => ⟨by rw [hp1v, (key.1 hle).1]; omega, (key.1 hle).2⟩, fun hlt => ?_⟩
    obtain ⟨hn, hfl, _, _⟩ := key.2 hlt
    exact ⟨IScalar.eq_of_val_eq hn, by rw [hp1v]; simpa using hfl⟩
  · intro ha hp
    by_cases hle : D ≤ action.amount.val
    · rw [hp1v, (key.1 hle).1]; omega
    · have := key.2 (by omega); have := hbpos (by omega); rw [hp1v]; omega
  · intro hn; apply IScalar.eq_of_val_eq; rw [hp1v]
    by_cases hp0 : action.position.scaled_amount.val = 0
    · omega
    · have ha0 : action.amount.val = 0 := by omega
      have hDpos : 0 < D := by
        have hDc := hD; unfold IsCeil at hDc; rw [ite_eq_left (by positivity)] at hDc
        have : 0 < action.position.scaled_amount.val * c.borrow_index.val := by have := hinv.bi_pos; positivity
        nlinarith
      obtain ⟨_, hfl, _, _⟩ := key.2 (by omega)
      rw [ha0] at hfl; simp only [zero_mul] at hfl
      have := isFloor_zero_eq hinv.bi_pos hfl; omega

theorem withhold_liquidation_fee_ok (env : Env) (c : market_cache.Cache) (g fee : Std.I128)
    (isl : Bool) (hsh : SharesInv c) (hsi : 0 < c.supply_index.val) (hfee : 0 ≤ fee.val)
    (hdec : c.params.asset_decimals.val < 27)
    (hG : g.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (net : Std.I128) (c' : market_cache.Cache)
    (h : ops.withdraw.withhold_liquidation_fee env c g isl fee = ok (net, c')) :
    (¬ (isl = true ∧ fee.val ≠ 0) → net = g ∧ c' = c) ∧
    (isl = true ∧ fee.val ≠ 0 → fee.val ≤ g.val ∧ net.val = g.val - fee.val) ∧
    SharesInv c' ∧ ∃ s : Int, 0 ≤ s ∧ (¬ (isl = true ∧ fee.val ≠ 0) → s = 0) ∧
      s * c.supply_index.val ≤ fee.val * 10^(27 - c.params.asset_decimals.val) * 10^27 ∧
      c'.revenue.val = c.revenue.val + s ∧ c'.supplied.val = c.supplied.val + s ∧
      c' = { c with revenue := c'.revenue, supplied := c'.supplied } := by
  have hzb : (0 : Int) * c.supply_index.val ≤ fee.val * 10^(27 - c.params.asset_decimals.val) * 10^27 := by
    rw [zero_mul]; exact mul_nonneg (mul_nonneg hfee (by positivity)) (by norm_num)
  unfold ops.withdraw.withhold_liquidation_fee at h
  obtain ⟨_, ha, h⟩ := bind_eq_ok h; have ha := massert_ok ha
  cases isl with
  | false =>
    simp only [Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
    exact ⟨fun _ => ⟨rfl, rfl⟩, fun h => by simp at h, hsh, 0, le_refl _, fun _ => rfl, hzb, by simp, by simp, rfl⟩
  | true =>
    by_cases hf0 : fee = 0#i128
    · simp only [hf0, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
      exact ⟨fun _ => ⟨rfl, rfl⟩, fun h => absurd (by simp [hf0]) h.2, hsh, 0, le_refl _, fun _ => rfl, hzb, by simp, by simp, rfl⟩
    · have hv : fee.val ≠ 0 := fun he => hf0 (IScalar.eq_of_val_eq (by simpa using he))
      simp only [hf0, ↓reduceIte] at h ha
      have hle : fee.val ≤ g.val := by simpa [IScalar.le_equiv] using ha
      obtain ⟨mp, hmp, h⟩ := bind_eq_ok h
      simp only [market_cache.Cache.impl.params, ok.injEq] at hmp; subst hmp
      obtain ⟨fr, hfr, h⟩ := bind_eq_ok h
      have hF : fee.val * 10^(27 - c.params.asset_decimals.val) ≤ g.val * 10^(27 - c.params.asset_decimals.val) :=
        mul_le_mul_of_nonneg_right hle (by positivity)
      have hfrv := spec_ok_eq (from_asset_spec env fee c.params.asset_decimals hdec
        ⟨le_trans (by norm_num) (by positivity : (0 : Int) ≤ _), by omega⟩) hfr
      obtain ⟨c1, hc1, h⟩ := bind_eq_ok h
      obtain ⟨hsh1, _, hne⟩ := spec_ok_eq (add_protocol_revenue_spec c fr hsh hsi (by rw [hfrv]; positivity)) hc1
      obtain ⟨o, ho, h⟩ := bind_eq_ok h; obtain ⟨n, hn, h⟩ := bind_eq_ok h
      simp only [ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
      have hnv := sub_unwrap_eq_ok _ _ (by intro v; simp [
        ops.withdraw.withhold_liquidation_fee.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]) _ _ _ _ ho hn
      obtain ⟨s, hs0, hsq, hr1, hs1, hce⟩ := hne (by rw [hfrv]; exact mul_ne_zero hv (by positivity))
      have hsle : s ≤ fr.val * 10^27 / c.supply_index.val := by
        rw [hsq _ (isFloor_ediv (fr.val * 10^27) c.supply_index.val hsi)]
        exact le_trans (min_le_left _ _) (min_le_right _ _)
      have hsb : s * c.supply_index.val ≤ fee.val * 10^(27 - c.params.asset_decimals.val) * 10^27 := by
        rw [← hfrv]; exact le_trans (Int.mul_le_mul_of_nonneg_right hsle (by omega)) (Int.ediv_mul_le _ (by omega))
      exact ⟨fun h => absurd ⟨rfl, hv⟩ h, fun _ => ⟨hle, hnv⟩, hsh1, s, hs0,
        fun h => absurd ⟨rfl, hv⟩ h, hsb, hr1, hs1, hce⟩

theorem gate_and_debit_ok (env : Env) (c : market_cache.Cache) (net : Std.I128) (skip : Bool)
    (c' : market_cache.Cache) (h : ops.withdraw.gate_and_debit env c net skip = ok c') :
    0 ≤ net.val ∧ net.val ≤ c.cash.val ∧
    (skip = false → ∃ u, guards.require_exit_utilization_below_max env c = ok u) ∧
    ¬ (c.supplied.val = 0 ∧ c.borrowed.val ≠ 0) ∧
    c'.cash.val = c.cash.val - net.val ∧ c' = { c with cash := c'.cash } := by
  unfold ops.withdraw.gate_and_debit at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, hu, h⟩ := bind_eq_ok h; obtain ⟨u2, hs, h⟩ := bind_eq_ok h
  have hd := (debit_cash_spec c net).1.mp ⟨c', h⟩
  obtain ⟨hcash, _, hce⟩ := (debit_cash_spec c net).2 c' h
  exact ⟨hd.1, hd.2, fun hsk => by subst hsk; exact ⟨_, by simpa using hu⟩,
    (require_supply_for_debt_spec env c).1 ⟨u2, hs⟩, hcash, hce⟩

theorem withdraw_accounting_spec (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r) :
    let amt := entry.action.amount.val
    let pos := entry.action.position.scaled_amount.val
    let G := r.mutation.actual_amount.val
    let new := r.mutation.position.scaled_amount.val
    0 ≤ amt ∧ 0 ≤ pos ∧ 0 ≤ entry.protocol_fee.val ∧
    0 ≤ G ∧ G ≤ amt ∧ 0 ≤ new ∧ new ≤ pos ∧
    (∀ rr H F : Int, IsHalfUp (pos * c.supply_index.val) (10^27) rr →
      IsHalfUp rr (10^(27 - c.params.asset_decimals.val)) H →
      IsFloor (pos * c.supply_index.val) (10^27 * 10^(27 - c.params.asset_decimals.val)) F →
      G ≤ F ∧ (H ≤ amt → new = 0 ∧ G = F) ∧
      (amt < H → G = amt ∧
        IsCeil (amt * 10^(27 - c.params.asset_decimals.val) * 10^27) c.supply_index.val
          (pos - new)) ∧
      (amt = 0 → 0 < H → new = pos)) ∧
    (0 < G → new < pos) ∧
    (0 < amt → 0 < pos → new < pos) ∧ (pos = 0 → new = 0) ∧
    (¬ (isl = true ∧ entry.protocol_fee.val ≠ 0) → r.net_transfer.val = G) ∧
    (isl = true ∧ entry.protocol_fee.val ≠ 0 → entry.protocol_fee.val ≤ G ∧
      r.net_transfer.val = G - entry.protocol_fee.val) ∧
    0 ≤ r.net_transfer.val ∧ r.net_transfer.val ≤ G ∧
    r.mutation.market_index = indexOf c ∧ r.mutation.asset_decimals = c.params.asset_decimals ∧
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
    ¬ (r.cache.supplied.val = 0 ∧ r.cache.borrowed.val ≠ 0) ∧
    (∃ s : Int, 0 ≤ s ∧ (¬ (isl = true ∧ entry.protocol_fee.val ≠ 0) → s = 0) ∧
      s ≤ pos - new ∧
      r.cache.supplied.val = c.supplied.val - (pos - new) + s ∧
      r.cache.revenue.val = c.revenue.val + s) ∧
    r.cache.cash.val = c.cash.val - r.net_transfer.val ∧
    r.cache = { c with supplied := r.cache.supplied, revenue := r.cache.revenue,
                       cash := r.cache.cash } := by
  intro amt pos G new
  unfold ops.withdraw.accounting at h
  obtain ⟨_, hfee, h⟩ := bind_eq_ok h; have hfee := nonneg_of_ok _ _ _ hfee
  obtain ⟨hamt, hpos, h⟩ := load_bind_ok hsync h
  obtain ⟨⟨bu, gr⟩, hrc, h⟩ := bind_eq_ok h; obtain ⟨⟨rem, c1⟩, hbp, h⟩ := bind_eq_ok h
  obtain ⟨⟨nt, c2⟩, hwh, h⟩ := bind_eq_ok h
  simp only [math.fp.Ray.raw, bind_ok] at h; obtain ⟨ec, hec, h⟩ := bind_eq_ok h
  unfold ops.withdraw.resolve_close_or_partial at hrc
  obtain ⟨⟨bu0, gr0⟩, hrw, hrc⟩ := bind_eq_ok hrc
  have ⟨rfl, rfl, hbpos⟩ : gr = gr0 ∧ bu = bu0 ∧ (gr0.val ≠ 0 → 0 < bu0.val) := by
    by_cases hg : gr0 = 0#i128
    · simp [hg] at hrc; obtain ⟨h1, h2⟩ := hrc; exact ⟨by rw [← h2, hg], h1.symm, fun hn => absurd (by simp [hg]) hn⟩
    · by_cases hb : 0 < bu0.val
      · simp [hg, hb, math.fp.Ray.raw] at hrc; exact ⟨hrc.2.symm, hrc.1.symm, fun _ => hb⟩
      · simp [hg, hb, math.fp.Ray.raw, market_cache.Cache.impl.env] at hrc
  have hdec27 : c.params.asset_decimals.val < 27 := by omega
  unfold market_cache.scale.Cache.resolve_withdrawal at hrw
  have hspec := spec_ok_eq (resolve_withdrawal_spec c.env entry.action.amount
    entry.action.position.scaled_amount c.supply_index c.params.asset_decimals hdec27
    hinv.si_pos hpos hamt hfit) hrw
  simp only at hspec
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - c.params.asset_decimals.val)
  obtain ⟨r0, hr0⟩ := isHalfUp_exists (pos * c.supply_index.val) (10^27) (by norm_num)
  obtain ⟨H0, hH0⟩ := isHalfUp_exists r0 (10^(27 - c.params.asset_decimals.val)) hk
  obtain ⟨F0, hF0⟩ := exists_isFloor (pos * c.supply_index.val)
    (10^27 * 10^(27 - c.params.asset_decimals.val)) (by positivity)
  obtain ⟨⟨hb0, hbpos'⟩, ⟨hg0, hgF, hga⟩, hfull, hpart⟩ := hspec r0 H0 F0 hr0 hH0 hF0
  unfold ops.withdraw.burn_position at hbp
  obtain ⟨c1', hc1, hbp⟩ := bind_eq_ok hbp; obtain ⟨rem', hrem, hbp⟩ := bind_eq_ok hbp
  simp only [ok.injEq, Prod.mk.injEq] at hbp
  have e1 := hbp.1.symm; have e2 := hbp.2.symm; subst e1; subst e2
  have hremv := (ray_checked_sub_eq_ok _ _ _ _ hrem).2.2.2
  obtain ⟨hsh1, _, _, hsup1, hc1e⟩ := burn_supply_preserves c c1 bu hinv.shares hc1
  obtain ⟨q, hq, hqlt⟩ := hfit
  have hFk : F0 * 10^(27 - c.params.asset_decimals.val) ≤ q := by
    have hFc := hF0; unfold IsFloor at hFc; rw [ite_eq_left (by positivity)] at hFc
    have hqc := hq; unfold IsHalfUp at hqc
    by_contra hc
    nlinarith [mul_le_mul_of_nonneg_right (by omega : q + 1 ≤ F0 * 10^(27 - c.params.asset_decimals.val)) (by norm_num : (0 : Int) ≤ 10^27)]
  have hsi1 : 0 < c1.supply_index.val := by rw [hc1e]; exact hinv.si_pos
  have hpar1 : c1.params = c.params := by rw [hc1e]
  obtain ⟨hwn, hwf, hsh2, s, hs0, hsz, hsb, hrev2, hsup2, hc2e⟩ :=
    withhold_liquidation_fee_ok env c1 gr entry.protocol_fee isl hsh1 hsi1 hfee
      (by rw [hpar1]; exact hdec27) (by
        rw [hpar1]
        have := mul_le_mul_of_nonneg_right hgF (le_of_lt hk); omega) nt c2 hwh
  obtain ⟨skip, c3, hgd, hr_eq⟩ : ∃ skip c3, ops.withdraw.gate_and_debit env c2 nt skip = ok c3 ∧
      r = { cache := c3, snapshot := snapOf c3, net_transfer := nt,
            mutation := ({ position := { scaled_amount := rem }, market_index := indexOf c3, actual_amount := gr, asset_decimals := c3.params.asset_decimals } : types.pool.PoolPositionMutation) } := by
    cases isl <;> (
      simp only [Bool.false_eq_true, ↓reduceIte] at h
      rcases bind_eq_ok h with ⟨c3, hg, h⟩
      rw [commit_eq, bind_ok, position_mutation_eq, bind_ok, ok.injEq] at h
      exact ⟨_, c3, hg, h.symm⟩)
  subst hr_eq
  obtain ⟨hnt0, _, _, h09, hcash3, hc3e⟩ := gate_and_debit_ok env c2 nt skip c3 hgd
  simp only [amt, pos, G, new] at *
  have hc3full : c3 = { c with supplied := c3.supplied, revenue := c3.revenue, cash := c3.cash } := by
    rw [hc3e, hc2e, hc1e]
  have hsup3 : c3.supplied = c2.supplied := by rw [hc3e]
  have hrev3 : c3.revenue = c2.revenue := by rw [hc3e]
  have hbor3 : c3.borrowed = c.borrowed := by rw [hc3full]
  have hpar3 : c3.params = c.params := by rw [hc3full]
  have hfe : ¬ (isl = true ∧ entry.protocol_fee.val ≠ 0) → nt = gr := fun hn => (hwn hn).1
  have hntG : nt.val ≤ gr.val := by
    by_cases hz : isl = true ∧ entry.protocol_fee.val ≠ 0
    · have := (hwf hz).2; omega
    · rw [hfe hz]
  have hsbu : s ≤ bu.val := by
    by_cases hz : isl = true ∧ entry.protocol_fee.val ≠ 0
    · rw [show c1.supply_index = c.supply_index by rw [hc1e], hpar1] at hsb
      have hfee_le := mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_right (hwf hz).1 (le_of_lt hk)) (by norm_num : (0 : Int) ≤ 10^27)
      have hgb : gr.val * 10^(27 - c.params.asset_decimals.val) * 10^27 ≤ bu.val * c.supply_index.val := by
        by_cases hle : H0 ≤ entry.action.amount.val
        · obtain ⟨hbe, hge⟩ := hfull hle
          have hFc := hF0; unfold IsFloor at hFc; rw [ite_eq_left (by positivity)] at hFc
          rw [show gr.val * 10^(27 - c.params.asset_decimals.val) * 10^27 =
              F0 * (10^27 * 10^(27 - c.params.asset_decimals.val)) by rw [hge]; ring, hbe]
          exact hFc.1
        · obtain ⟨hge, _, hc, _⟩ := hpart (by omega); rwa [hge]
      exact le_of_mul_le_mul_right (le_trans hsb (le_trans hfee_le hgb)) hinv.si_pos
    · rw [hsz hz]; exact hb0
  refine ⟨hamt, hpos, hfee, hg0, hga, by rw [hremv]; omega, by rw [hremv]; omega, ?_,
    fun _ => by have := hbpos (by omega); rw [hremv]; omega, ?_,
    fun _ => by rw [hremv]; omega, fun hn => by rw [hfe hn], hwf, hnt0, hntG,
    by unfold indexOf; rw [hc3full], by simp [hpar3], by simp, ?_,
    by rw [hsup3, hbor3, show c.borrowed = c2.borrowed by rw [hc2e, hc1e]]; exact h09,
    ⟨s, hs0, hsz, by rw [hremv]; omega, by rw [hsup3, hsup2, hsup1, hremv]; ring,
      by rw [hrev3, hrev2, show c1.revenue = c.revenue by rw [hc1e]]⟩,
    by rw [hcash3, show c2.cash = c.cash by rw [hc2e, hc1e]], hc3full⟩
  · intro rr H F hrr hH hF
    cases IsHalfUp.unique (by norm_num) hrr hr0
    cases IsHalfUp.unique hk hH hH0; cases IsFloor.unique (by positivity) hF hF0
    refine ⟨hgF, fun hle => ⟨by rw [hremv, (hfull hle).1]; omega, (hfull hle).2⟩,
      fun hlt => by obtain ⟨hg, hc, _, _⟩ := hpart hlt; exact ⟨by rw [hg], by rw [hremv]; simpa using hc⟩,
      fun ha0 _ => ?_⟩
    obtain ⟨_, hc, _, _⟩ := hpart (by omega); rw [ha0] at hc
    have := isCeil_zero_eq hinv.si_pos (by simpa only [zero_mul] using hc); rw [hremv]; omega
  · intro ha hp
    by_cases hle : H0 ≤ entry.action.amount.val
    · rw [hremv, (hfull hle).1]; omega
    · obtain ⟨hg, _, _, _⟩ := hpart (by omega); have := hbpos (by rw [hg]; omega); rw [hremv]; omega
  · exact hinv.of_eq ⟨by rw [hrev3]; exact hsh2.1, by rw [hrev3, hsup3]; exact hsh2.2.1,
      by rw [hbor3]; exact hinv.shares.2.2⟩ (by rw [hcash3]; omega) (by rw [hc3full]) (by rw [hc3full])

end PoolAeneas.Proofs
