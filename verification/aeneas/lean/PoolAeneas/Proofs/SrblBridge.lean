import PoolAeneas.Proofs.Legs2

/-! # SRBL keyed drafts refined by the extracted pool legs

`srbl repo --strict --package pool` (soroban-lean `a81ac07`) checks six
`state-keyed_member_reconciliation` drafts. Each draft is a lemma about a
straight-line `step` function that SRBL builds from the Rust source. The
`step` functions below are copied from those drafts without change.

Each theorem here states that the Aeneas-extracted leg (`pool_aeneas.ops.*`)
gives the `cash` value that the draft's `step` gives. The pre-state is the
`cash` of the synced market cache. `synced_cash_eq_stored` ties that value to
the stored `PoolStateRaw`. The post-state is the `cash` of the snapshot that
`Cache.commit` writes (`commit_eq`). -/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

namespace PoolAeneas.Srbl

/-! Draft `state-keyed_member_reconciliation-7ab874f47fa51423321e` (`pool::borrow`). -/
namespace Keyed0
def step (pre : Int) (v_entry_action_amount : Int) : Int :=
  let c1 := pre  -- read state.cash
  let c2 := c1  -- copy state.cash
  let c3 := c2  -- copy cache.cash
  let c4 := c3 - v_entry_action_amount
  let c5 := c4  -- copy cache__2.cash
  let c6 := c5  -- copy state__1.cash
  c6
end Keyed0

/-! Draft `state-keyed_member_reconciliation-8fb383f1160f73d49811` (`pool::repay`). -/
namespace Keyed1
def step (pre : Int) (v_entry_amount : Int) (v_overpayment : Int) : Int :=
  let c1 := pre  -- read state.cash
  let c2 := c1  -- copy state.cash
  let c3 := c2  -- copy cache.cash
  let c4 := c3 + v_entry_amount
  let c5 := c4 - v_overpayment
  let c6 := c5  -- copy cache__2.cash
  let c7 := c6  -- copy state__1.cash
  c7
end Keyed1

/-! Draft `state-keyed_member_reconciliation-fb02d97cc6c066fc42df` (`pool::supply`). -/
namespace Keyed2
def step (pre : Int) (v_entry_action_amount : Int) : Int :=
  let c1 := pre  -- read state.cash
  let c2 := c1  -- copy state.cash
  let c3 := c2  -- copy cache.cash
  let c4 := c3 + v_entry_action_amount
  let c5 := c4  -- copy cache__2.cash
  let c6 := c5  -- copy state__1.cash
  c6
end Keyed2

/-! Draft `state-keyed_member_reconciliation-cb5ca7c24230150e8852` (`pool::withdraw`). -/
namespace Keyed3
def step (pre : Int) (v_gross_amount : Int) : Int :=
  let c1 := pre  -- read state.cash
  let c2 := c1  -- copy state.cash
  let c3 := c2  -- copy cache.cash
  let c4 := c3 - v_gross_amount
  let c5 := c4  -- copy cache__2.cash
  let c6 := c5  -- copy state__1.cash
  c6
end Keyed3

/-! Drafts `state-keyed_member_reconciliation-a734f7dac60955acec01` and
`state-keyed_member_reconciliation-fbeacc5ff25373836b2d` (`pool::withdraw`).
The two drafts have the same `step`. -/
namespace Keyed4
def step (pre : Int) (v_gross_amount : Int) (v_entry_protocol_fee : Int) : Int :=
  let c1 := pre  -- read state.cash
  let c2 := c1  -- copy state.cash
  let c3 := c2  -- copy cache.cash
  let c4 := c3 - v_gross_amount
  let c5 := c4 + v_entry_protocol_fee
  let c6 := c5  -- copy cache__2.cash
  let c7 := c6  -- copy state__1.cash
  c7
end Keyed4

end PoolAeneas.Srbl

namespace PoolAeneas.Proofs

open PoolAeneas.Srbl

/-- The synced cache keeps the stored `cash`: the draft's `read state.cash`. -/
theorem synced_cash_eq_stored (env : Env) (k : types.pool.HubAssetKey)
    (st : types.pool.PoolStateRaw) (c0 c : market_cache.Cache)
    (hst : storedState k = ok st) (hload : market_cache.Cache.load env k = ok c0)
    (hinv : PoolInv c0) (hp : RatesProofs.ValidRateModel c0.params)
    (hsync : ops.synced_market env k = ok c) :
    c.cash = st.cash := by
  have h := spec_ok_eq (synced_market_spec env k c0 hload hinv hp) hsync
  rw [h.2.1, (load_ok env k st c0 hst hload).2.2.2.2.2.1]

/-- `pool::supply`: the extracted leg refines draft Keyed2 on `cash`. -/
theorem supply_cash_refines_srbl (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (entry.action.amount.val * 10^(27 - c.params.asset_decimals.val)
      * 10^27) c.supply_index.val q ∧ q < 2^127)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (h : ops.supply.apply env entry = ok r) :
    r.2.cash.val = Keyed2.step c.cash.val entry.action.amount.val := by
  obtain ⟨_, _, _, c', _, _, _, _, _, _, _, _, hsnap, _, _, hcash, _⟩ :=
    supply_apply_spec env entry c hsync hinv hdec hA hfit r h
  rw [hsnap]; simp only [snapOf, Keyed2.step]; exact hcash

/-- `pool::borrow`: the extracted leg refines draft Keyed0 on `cash`. -/
theorem borrow_cash_refines_srbl (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hA : entry.action.amount.val * 10^(27 - c.params.asset_decimals.val) < 2^127)
    (r : ops.borrow.BorrowOutcome) (h : ops.borrow.accounting env entry = ok r) :
    r.snapshot.cash.val = Keyed0.step c.cash.val entry.action.amount.val := by
  obtain ⟨-, -, -, -, minted, -, -, -, -, -, -, hsnap, -, -, hcash, -⟩ :=
    borrow_accounting_spec env entry c hsync hinv hdec hA r h
  rw [hsnap]; simp only [snapOf, Keyed0.step]; exact hcash

/-- `pool::repay`: the extracted leg refines draft Keyed1 on `cash`. -/
theorem repay_cash_refines_srbl (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (hsync : ops.synced_market env action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsCeil (action.position.scaled_amount.val * c.borrow_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.repay.RepayOutcome) (h : ops.repay.accounting env action = ok r) :
    r.snapshot.cash.val = Keyed1.step c.cash.val action.amount.val r.overpayment.val := by
  obtain ⟨-, -, -, -, hov, -, -, -, -, -, -, -, hsnap, -, -, hcash, -⟩ :=
    repay_accounting_spec env action c hsync hinv hdec hfit r h
  rw [hsnap]; simp only [snapOf, Keyed1.step]; omega

/-- `pool::withdraw` without a withheld fee: the extracted leg refines draft Keyed3. -/
theorem withdraw_cash_refines_srbl (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r)
    (hNoFee : ¬ (isl = true ∧ entry.protocol_fee.val ≠ 0)) :
    r.snapshot.cash.val = Keyed3.step c.cash.val r.mutation.actual_amount.val := by
  have hs := withdraw_accounting_spec env isl entry c hsync hinv hdec hfit r h
  dsimp only at hs
  obtain ⟨-, -, -, -, -, -, -, -, -, -, -, hnf, -, -, -, -, -, hsnap, -, -, -, hcash, -⟩ := hs
  have hnet := hnf hNoFee
  rw [hsnap]; simp only [snapOf, Keyed3.step]; omega

/-- `pool::withdraw` with a withheld liquidation fee: the extracted leg refines
drafts Keyed4 and Keyed5. -/
theorem withdraw_fee_cash_refines_srbl (env : Env) (isl : Bool) (entry : types.pool.PoolWithdrawEntry)
    (c : market_cache.Cache) (hsync : ops.synced_market env entry.action.hub_asset = ok c)
    (hinv : PoolInv c) (hdec : c.params.asset_decimals.val ≤ 18)
    (hfit : ∃ q : Int, IsHalfUp (entry.action.position.scaled_amount.val * c.supply_index.val)
      (10^27) q ∧ q < 2^127)
    (r : ops.withdraw.WithdrawOutcome) (h : ops.withdraw.accounting env isl entry = ok r)
    (hFee : isl = true ∧ entry.protocol_fee.val ≠ 0) :
    r.snapshot.cash.val =
      Keyed4.step c.cash.val r.mutation.actual_amount.val entry.protocol_fee.val := by
  have hs := withdraw_accounting_spec env isl entry c hsync hinv hdec hfit r h
  dsimp only at hs
  obtain ⟨-, -, -, -, -, -, -, -, -, -, -, -, hf, -, -, -, -, hsnap, -, -, -, hcash, -⟩ := hs
  have hnet := (hf hFee).2
  rw [hsnap]; simp only [snapOf, Keyed4.step]; omega

end PoolAeneas.Proofs
