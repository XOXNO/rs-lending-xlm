import PoolAeneas.Proofs.ValueCeiling
import Mathlib.Algebra.BigOperators.Group.Finset.Basic

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas
open scoped BigOperators

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

/-- Raw supply and debt shares for each account in one market. -/
abbrev AccountShareBook (n : Nat) := Fin n → Int × Int

/-- INV-ACCT-10 for a finite book representing all accounts in one market. -/
structure SharesReconcile {n : Nat} (c : market_cache.Cache) (book : AccountShareBook n) : Prop where
  supply : (∑ i, (book i).1) + c.revenue.val = c.supplied.val
  debt : (∑ i, (book i).2) = c.borrowed.val
  nonnegative : ∀ i, 0 ≤ (book i).1 ∧ 0 ≤ (book i).2

/-- A newly created zero-share market reconciles with an empty account book. -/
theorem SharesReconcile.empty (c : market_cache.Cache)
    (hSupply : c.supplied.val = 0) (hDebt : c.borrowed.val = 0)
    (hRevenue : c.revenue.val = 0) :
    SharesReconcile c (fun i : Fin 0 => nomatch i) := by
  constructor
  · simp [hSupply, hRevenue]
  · simp [hDebt]
  · intro i
    exact Fin.elim0 i

/-- A zero-share market reconciles with an all-zero book of any fixed finite
account universe, including the complete `u64` account-ID space. -/
theorem SharesReconcile.zeroBook {n : Nat} (c : market_cache.Cache)
    (hSupply : c.supplied.val = 0) (hDebt : c.borrowed.val = 0)
    (hRevenue : c.revenue.val = 0) :
    SharesReconcile c (fun _ : Fin n => (0, 0)) := by
  constructor
  · simp [hSupply, hRevenue]
  · simp [hDebt]
  · intro _
    exact ⟨le_refl _, le_refl _⟩

/-- Creating an account with no positions extends the complete account book
without changing the market totals. -/
theorem SharesReconcile.append_zero {n : Nat} {c : market_cache.Cache}
    {book : AccountShareBook n} (h : SharesReconcile c book) :
    SharesReconcile c (Fin.snoc book (0, 0)) := by
  constructor
  · rw [Fin.sum_univ_castSucc]
    simpa only [Fin.snoc_castSucc, Fin.snoc_last, Prod.fst, add_zero] using h.supply
  · rw [Fin.sum_univ_castSucc]
    simpa only [Fin.snoc_castSucc, Fin.snoc_last, Prod.snd, add_zero] using h.debt
  · intro j
    cases j using Fin.lastCases with
    | last => simp
    | cast j => simpa only [Fin.snoc_castSucc] using h.nonnegative j

theorem sum_update {n : Nat} (book : AccountShareBook n) (i : Fin n)
    (position : Int × Int) (shares : Int × Int → Int) :
    (∑ j, shares (Function.update book i position j)) =
      (∑ j, shares (book j)) - shares (book i) + shares position := by
  let others := (Finset.univ : Finset (Fin n)).erase i
  have hOther : (∑ j ∈ others, shares (Function.update book i position j)) =
      ∑ j ∈ others, shares (book j) := by
    exact Finset.sum_congr rfl fun j hj => by
      rw [Function.update_of_ne (Finset.ne_of_mem_erase hj)]
  have hmem : i ∈ (Finset.univ : Finset (Fin n)) := Finset.mem_univ _
  have hOld := Finset.sum_erase_add (Finset.univ : Finset (Fin n)) (fun j => shares (book j)) hmem
  have hNew := Finset.sum_erase_add (Finset.univ : Finset (Fin n))
    (fun j => shares (Function.update book i position j)) hmem
  change _ + shares (book i) = _ at hOld
  change (∑ j ∈ others, shares (Function.update book i position j)) +
    shares (Function.update book i position i) = _ at hNew
  rw [hOther, Function.update_self] at hNew
  dsimp [others] at hNew
  omega

/-- Reconcile a single account replacement from exact pool-total deltas. -/
theorem SharesReconcile.update {n : Nat} {c c' : market_cache.Cache}
    {book : AccountShareBook n} (h : SharesReconcile c book) (i : Fin n)
    (position : Int × Int) (hPosition : 0 ≤ position.1 ∧ 0 ≤ position.2)
    (hSupply : c'.supplied.val - c'.revenue.val =
      c.supplied.val - c.revenue.val - (book i).1 + position.1)
    (hDebt : c'.borrowed.val = c.borrowed.val - (book i).2 + position.2) :
    SharesReconcile c' (Function.update book i position) := by
  constructor
  · rw [sum_update book i position Prod.fst]
    have := h.supply
    omega
  · rw [sum_update book i position Prod.snd, h.debt, hDebt]
  · intro j
    by_cases hj : j = i
    · subst j
      simpa using hPosition
    · simpa only [Function.update_of_ne hj] using h.nonnegative j

/-- With all other positions fixed, a market's raw totals determine the only
reconciling replacement for the affected account. -/
theorem SharesReconcile.update_unique {n : Nat} {c : market_cache.Cache}
    {book : AccountShareBook n} {i : Fin n} {a b : Int × Int}
    (ha : SharesReconcile c (Function.update book i a))
    (hb : SharesReconcile c (Function.update book i b)) : a = b := by
  apply Prod.ext
  · have hA := ha.supply
    have hB := hb.supply
    rw [sum_update book i a Prod.fst] at hA
    rw [sum_update book i b Prod.fst] at hB
    omega
  · have hA := ha.debt
    have hB := hb.debt
    rw [sum_update book i a Prod.snd] at hA
    rw [sum_update book i b Prod.snd] at hB
    omega

/-- Credit-mode liquidation moves shares between two distinct accounts and
reclassifies only the fee as revenue. The equality `seized = credited + fee`
is the split proved in the controller arithmetic library. No pool cash moves. -/
theorem credit_liquidation_reconciles {n : Nat} (c c' : market_cache.Cache)
    (book : AccountShareBook n) (debtor receiver : Fin n)
    (hDistinct : debtor ≠ receiver) (seized credited fee : Int)
    (hBook : SharesReconcile c book)
    (hSplit : seized = credited + fee)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (book debtor).1)
    (hPoolSupply : c'.supplied = c.supplied)
    (hPoolDebt : c'.borrowed = c.borrowed)
    (hRevenue : c'.revenue.val = c.revenue.val + fee)
    (hCash : c'.cash = c.cash) :
    let book' := Function.update
      (Function.update book debtor ((book debtor).1 - seized, (book debtor).2))
      receiver ((book receiver).1 + credited, (book receiver).2)
    SharesReconcile c' book' ∧ c'.cash = c.cash := by
  intro book'
  have hOther : Function.update book debtor ((book debtor).1 - seized, (book debtor).2) receiver =
      book receiver := by simp [Function.update_of_ne hDistinct.symm]
  have hSupply1 := sum_update book debtor
    ((book debtor).1 - seized, (book debtor).2) Prod.fst
  have hSupply2 := sum_update
    (Function.update book debtor ((book debtor).1 - seized, (book debtor).2)) receiver
    ((book receiver).1 + credited, (book receiver).2) Prod.fst
  rw [hOther] at hSupply2
  have hDebt1 := sum_update book debtor
    ((book debtor).1 - seized, (book debtor).2) Prod.snd
  have hDebt2 := sum_update
    (Function.update book debtor ((book debtor).1 - seized, (book debtor).2)) receiver
    ((book receiver).1 + credited, (book receiver).2) Prod.snd
  rw [hOther] at hDebt2
  refine ⟨?_, hCash⟩
  constructor
  · change (∑ j, (book' j).1) + c'.revenue.val = c'.supplied.val
    dsimp only [book']
    rw [hSupply2, hSupply1, hRevenue, hPoolSupply]
    have := hBook.supply
    omega
  · change (∑ j, (book' j).2) = c'.borrowed.val
    dsimp only [book']
    rw [hDebt2, hDebt1, hPoolDebt]
    have := hBook.debt
    omega
  · intro j
    by_cases hReceiver : j = receiver
    · subst j
      simp only [book', Function.update_self]
      have := (hBook.nonnegative receiver).1
      have := (hBook.nonnegative receiver).2
      exact ⟨by omega, by omega⟩
    · by_cases hDebtor : j = debtor
      · subst j
        simp only [book', Function.update_of_ne hDistinct, Function.update_self]
        have := (hBook.nonnegative debtor).2
        exact ⟨by omega, by omega⟩
      · simpa only [book', Function.update_of_ne hReceiver, Function.update_of_ne hDebtor]
          using hBook.nonnegative j

private theorem SharesReconcile.position_le {n : Nat} {c : market_cache.Cache}
    {book : AccountShareBook n} (h : SharesReconcile c book) (i : Fin n)
    (hInv : PoolInv c) : (book i).1 ≤ c.supplied.val ∧ (book i).2 ≤ c.borrowed.val := by
  have hSupply : (book i).1 ≤ ∑ j, (book j).1 :=
    Finset.single_le_sum (f := fun j => (book j).1) (fun j _ => (h.nonnegative j).1) (Finset.mem_univ i)
  have hDebt : (book i).2 ≤ ∑ j, (book j).2 :=
    Finset.single_le_sum (f := fun j => (book j).2) (fun j _ => (h.nonnegative j).2) (Finset.mem_univ i)
  have := h.supply
  have := h.debt
  have := hInv.shares.1
  omega

def settlementShares (r : types.pool.PoolNetSettleResult) : Int × Int :=
  (r.supply_position.scaled_amount.val, r.debt_position.scaled_amount.val)

def netSettleValueScale (c : market_cache.Cache) : Int :=
  10^27 * 10^(27 - c.params.asset_decimals.val)

/-- The accounting cache after a successful net settle on an already-synced market. -/
def netSettleCache (c : market_cache.Cache) (snapshot : types.pool.MarketStateSnapshot) :
    market_cache.Cache :=
  { c with supplied := snapshot.supplied, borrowed := snapshot.borrowed }

/-- A successful net settle reconciles when its returned positions replace the input positions.
The bounds compare the value of debt retired, the settled native amount, and the value of
supply surrendered, all in the same precision. They include zero and full closes. -/
theorem net_settle_reconciles {n : Nat} (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hSupply : entry.supply_position.scaled_amount.val = (book i).1)
    (hDebt : entry.debt_position.scaled_amount.val = (book i).2)
    (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (hRun : netSettleWithLoad env entry (ok c) = ok r) :
    let c' := netSettleCache c r.2
    r.2 = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' ∧
      SharesReconcile c' (Function.update book i (settlementShares r.1)) ∧
      0 ≤ r.1.settled_amount.val ∧
      ((book i).2 - (settlementShares r.1).2) * c.borrow_index.val ≤
        r.1.settled_amount.val * netSettleValueScale c ∧
      r.1.settled_amount.val * netSettleValueScale c ≤
        ((book i).1 - (settlementShares r.1).1) * c.supply_index.val := by
  obtain ⟨hSupplyLe, hDebtLe⟩ := hBook.position_le i hInv
  rw [← hSupply] at hSupplyLe
  rw [← hDebt] at hDebtLe
  have hFitSupply := hValue.1.fits_floor hInv.si_pos.le hSupplyLe
  have hFitDebt := hValue.2.fits_ceil hInv.bi_pos.le hDebtLe
  obtain ⟨_, _, _, hGross, _, hNewSupply, hSupplyDecrease, hNewDebt, hDebtDecrease, _,
    hZero, hBounds, _, c', hSnapshot, hInv', _, hMarketSupply, hMarketDebt, hCache⟩ :=
    net_settle_with_load_spec env entry (ok c) c rfl hInv hDecimals hFitSupply hFitDebt r hRun
  have hCeiling : ValueCeil c' := by
    rw [hSupply] at hMarketSupply
    rw [hDebt] at hMarketDebt
    refine hValue.of_le ?_ ?_
    · rw [show c'.supply_index = c.supply_index by rw [hCache]]
      rw [hSupply] at hSupplyDecrease
      exact Int.mul_le_mul_of_nonneg_right (by omega) hInv.si_pos.le
    · rw [show c'.borrow_index = c.borrow_index by rw [hCache]]
      rw [hDebt] at hDebtDecrease
      exact Int.mul_le_mul_of_nonneg_right (by omega) hInv.bi_pos.le
  have hResultCache : netSettleCache c r.2 = c' := by
    rw [hSnapshot]
    exact hCache.symm
  dsimp only
  rw [hResultCache]
  refine ⟨hSnapshot, hInv', hCeiling, ?_, hGross, ?_⟩
  · apply hBook.update i _ ⟨hNewSupply, hNewDebt⟩
    · rw [hMarketSupply, show c'.revenue = c.revenue by rw [hCache], hSupply]
      simp only [settlementShares]
      omega
    · rw [hMarketDebt, hDebt]
      simp only [settlementShares]
      omega
  · simp only [settlementShares, ← hSupply, ← hDebt]
    rcases eq_or_lt_of_le hGross with hZeroGross | hPositive
    · obtain ⟨hs, hd⟩ := hZero hZeroGross.symm
      rw [hs, hd, ← hZeroGross]
      simp
    · have hUnit : 0 < netSettleValueScale c := by unfold netSettleValueScale; positivity
      obtain ⟨supplyValue, hFloor⟩ :=
        IsFloor.exists (entry.supply_position.scaled_amount.val * c.supply_index.val)
          (netSettleValueScale c) hUnit.ne'
      obtain ⟨debtValue, hCeil⟩ :=
        IsCeil.exists (entry.debt_position.scaled_amount.val * c.borrow_index.val)
          (netSettleValueScale c) hUnit.ne'
      obtain ⟨hLe, hCloseSupply, hCloseDebt, hPartialSupply, hPartialDebt⟩ :=
        hBounds supplyValue debtValue hFloor hCeil
      obtain ⟨hLeSupply, hLeDebt⟩ := hLe hPositive
      constructor
      · rcases eq_or_lt_of_le hLeDebt with hClose | hPartial
        · rw [hCloseDebt hPositive hClose, hClose, sub_zero]
          unfold IsCeil at hCeil
          rw [ite_eq_left hUnit] at hCeil
          exact hCeil.1
        · simpa only [netSettleValueScale, mul_assoc, mul_comm (10^27 : Int)] using hPartialDebt hPositive hPartial
      · rcases eq_or_lt_of_le hLeSupply with hClose | hPartial
        · rw [hCloseSupply hPositive hClose, hClose, sub_zero]
          unfold IsFloor at hFloor
          rw [ite_eq_left hUnit] at hFloor
          exact hFloor.1
        · simpa only [netSettleValueScale, mul_assoc, mul_comm (10^27 : Int)] using hPartialSupply hPositive hPartial

/-- Successive net settles on one market with no intervening change to its accounting cache.
Each step uses the current account positions and carries forward the returned positions. -/
inductive NetSettleTrace {n : Nat} :
    market_cache.Cache → AccountShareBook n → List Int → market_cache.Cache →
      AccountShareBook n → Prop where
  | nil (c : market_cache.Cache) (book : AccountShareBook n) : NetSettleTrace c book [] c book
  | cons {c final : market_cache.Cache} {book finalBook : AccountShareBook n} {rest : List Int}
      (i : Fin n) (env : Env) (entry : types.pool.PoolNetSettleEntry)
      (r : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
      (hMarket : entry.hub_asset = c.hub_asset)
      (hSupply : entry.supply_position.scaled_amount.val = (book i).1)
      (hDebt : entry.debt_position.scaled_amount.val = (book i).2)
      (hRun : netSettleWithLoad env entry (ok c) = ok r)
      (hRest : NetSettleTrace (netSettleCache c r.2)
        (Function.update book i (settlementShares r.1)) rest final finalBook) :
      NetSettleTrace c book (r.1.settled_amount.val :: rest) final finalBook

/-- At fixed indexes the rounding inequalities telescope for any number of successful
settlements across accounts. There is no per-operation error term. -/
theorem net_settle_trace_reconciles {n : Nat} {c final : market_cache.Cache}
    {book finalBook : AccountShareBook n} {amounts : List Int}
    (hTrace : NetSettleTrace c book amounts final finalBook)
    (hBook : SharesReconcile c book) (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18) :
    SharesReconcile final finalBook ∧ PoolInv final ∧ ValueCeil final ∧
      final.cash = c.cash ∧ final.revenue = c.revenue ∧
      final.supply_index = c.supply_index ∧ final.borrow_index = c.borrow_index ∧
      0 ≤ amounts.sum ∧
      (c.borrowed.val - final.borrowed.val) * c.borrow_index.val ≤
        amounts.sum * netSettleValueScale c ∧
      amounts.sum * netSettleValueScale c ≤
        (c.supplied.val - final.supplied.val) * c.supply_index.val := by
  induction hTrace with
  | nil => exact ⟨hBook, hInv, hValue, rfl, rfl, rfl, rfl, by simp⟩
  | @cons c final book finalBook rest i env entry r _ hSupply hDebt hRun hRest ih =>
    obtain ⟨_, hNextInv, hNextValue, hNextBook, hAmount, hDebtBound, hSupplyBound⟩ :=
      net_settle_reconciles env entry c book i hBook hInv hValue hDecimals hSupply hDebt r hRun
    obtain ⟨hFinalBook, hFinalInv, hFinalValue, hCash, hRevenue, hSupplyIndex, hBorrowIndex,
      hRestAmount, hRestDebt, hRestSupply⟩ := ih hNextBook hNextInv hNextValue hDecimals
    change final.cash = c.cash at hCash
    change final.revenue = c.revenue at hRevenue
    change final.supply_index = c.supply_index at hSupplyIndex
    change final.borrow_index = c.borrow_index at hBorrowIndex
    have hDeltaSupply : c.supplied.val - (netSettleCache c r.2).supplied.val =
        (book i).1 - (settlementShares r.1).1 := by
      have hOld := hBook.supply
      have hNew := hNextBook.supply
      rw [sum_update book i (settlementShares r.1) Prod.fst] at hNew
      change _ + c.revenue.val = _ at hNew
      omega
    have hDeltaDebt : c.borrowed.val - (netSettleCache c r.2).borrowed.val =
        (book i).2 - (settlementShares r.1).2 := by
      have hNew := hNextBook.debt
      rw [sum_update book i (settlementShares r.1) Prod.snd, hBook.debt] at hNew
      omega
    rw [← hDeltaDebt] at hDebtBound
    rw [← hDeltaSupply] at hSupplyBound
    refine ⟨hFinalBook, hFinalInv, hFinalValue, hCash, hRevenue, hSupplyIndex, hBorrowIndex,
      by simp only [List.sum_cons]; omega, ?_, ?_⟩
    · change ((netSettleCache c r.2).borrowed.val - final.borrowed.val) * c.borrow_index.val ≤
        rest.sum * netSettleValueScale c at hRestDebt
      simp only [List.sum_cons, add_mul, sub_mul] at hDebtBound hRestDebt ⊢
      omega
    · change rest.sum * netSettleValueScale c ≤
        ((netSettleCache c r.2).supplied.val - final.supplied.val) * c.supply_index.val at hRestSupply
      simp only [List.sum_cons, add_mul, sub_mul] at hSupplyBound hRestSupply ⊢
      omega

/-- The accounting cache after a successful seizure on an already-synced market. -/
def seizeCache (c : market_cache.Cache) (snapshot : types.pool.MarketStateSnapshot) :
    market_cache.Cache :=
  { c with
    revenue := snapshot.revenue
    borrowed := snapshot.borrowed
    supply_index := snapshot.supply_index }

/-- A full seizure retires the corresponding account position. Deposit shares become
revenue, while debt shares leave the pool debt book and can write down the supply index. -/
theorem seize_reconciles {n : Nat} (env : Env) (entry : types.pool.PoolSeizeEntry)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hInv : PoolInv c) (hValue : ValueCeil c)
    (hShares : entry.position.scaled_amount.val =
      match entry.side with | .Deposit => (book i).1 | .Borrow => (book i).2)
    (r : types.pool.MarketStateSnapshot) (hRun : seizeWithLoad env entry (ok c) = ok r) :
    let c' := seizeCache c r
    let position := match entry.side with
      | .Deposit => (0, (book i).2)
      | .Borrow => ((book i).1, 0)
    r = snapOf c' ∧ PoolInv c' ∧ ValueCeil c' ∧
      SharesReconcile c' (Function.update book i position) ∧
      (entry.side = .Deposit → c'.revenue.val = c.revenue.val + (book i).1 ∧ c'.borrowed = c.borrowed) ∧
      (entry.side = .Borrow → c'.borrowed.val = c.borrowed.val - (book i).2 ∧
        c'.revenue = c.revenue ∧ c'.supply_index.val ≤ c.supply_index.val) := by
  obtain ⟨_, c', hSnapshot, hInv', _, hDeposit, hBorrow⟩ :=
    seize_with_load_spec env entry (ok c) c rfl hInv hValue.supply_value_fits r hRun
  have ⟨hSupply, hDebt⟩ := hBook.nonnegative i
  cases hSide : entry.side with
  | Deposit =>
    obtain ⟨hRevenue, hCache⟩ := hDeposit hSide
    have hResultCache : seizeCache c r = c' := by
      simp only [hSnapshot, seizeCache, snapOf]
      conv_rhs => rw [hCache]
      rw [show c'.borrowed = c.borrowed by rw [hCache],
        show c'.supply_index = c.supply_index by rw [hCache]]
    simp only [hSide] at hShares
    dsimp only
    rw [hResultCache]
    have hBorrowed : c'.borrowed = c.borrowed := by rw [hCache]
    have hCeiling : ValueCeil c' := by
      unfold ValueCeil
      rw [show c'.supplied = c.supplied by rw [hCache], hBorrowed,
        show c'.supply_index = c.supply_index by rw [hCache],
        show c'.borrow_index = c.borrow_index by rw [hCache]]
      exact hValue
    refine ⟨hSnapshot, hInv', hCeiling, ?_, fun _ => ⟨by omega, hBorrowed⟩, by simp⟩
    apply hBook.update i (0, (book i).2) ⟨le_rfl, hDebt⟩
    · rw [show c'.supplied = c.supplied by rw [hCache]]
      simp only
      omega
    · rw [hBorrowed]
      simp
  | Borrow =>
    obtain ⟨hBurn, hIndex, hCache⟩ := hBorrow hSide
    have hResultCache : seizeCache c r = c' := by
      simp only [hSnapshot, seizeCache, snapOf]
      conv_rhs => rw [hCache]
      rw [show c'.revenue = c.revenue by rw [hCache]]
    simp only [hSide] at hShares
    dsimp only
    rw [hResultCache]
    have hRevenue : c'.revenue = c.revenue := by rw [hCache]
    have hSupplied : c'.supplied = c.supplied := by rw [hCache]
    have hCeiling : ValueCeil c' := by
      have hTotal : 0 ≤ c.supplied.val := by have := hInv.shares; unfold SharesInv at this; omega
      refine hValue.of_le ?_ ?_
      · rw [hSupplied]
        exact Int.mul_le_mul_of_nonneg_left hIndex hTotal
      · rw [show c'.borrow_index = c.borrow_index by rw [hCache]]
        exact Int.mul_le_mul_of_nonneg_right (by omega) hInv.bi_pos.le
    refine ⟨hSnapshot, hInv', hCeiling, ?_, by simp, fun _ => ⟨by omega, hRevenue, hIndex⟩⟩
    apply hBook.update i ((book i).1, 0) ⟨hSupply, le_rfl⟩
    · rw [hSupplied, hRevenue]
      simp
    · simp only
      omega

/-- Interest accrual can mint revenue shares and move indexes without changing
the shares that belong to accounts. -/
theorem global_sync_reconciles {n : Nat} (env : Env) (c : market_cache.Cache)
    (book : AccountShareBook n) (hBook : SharesReconcile c book) (hDomain : AccrualDomain c) :
    interest.global_sync env c ⦃ c' => SharesReconcile c' book ⦄ := by
  apply WP.spec_mono (global_sync_spec env c hDomain)
  rintro c' (⟨_, rfl⟩ | ⟨_, _, mid, hMid, _, rfl⟩)
  · exact hBook
  · obtain ⟨_, _, _, _, _, feeShares, _, hRevenue, hSupply, hCache⟩ := hMid
    have hDebt : mid.borrowed = c.borrowed := by rw [hCache]
    constructor
    · change _ + mid.revenue.val = mid.supplied.val
      rw [hRevenue, hSupply, ← hBook.supply]
      omega
    · change _ = mid.borrowed.val
      rw [hDebt]
      exact hBook.debt
    · exact hBook.nonnegative

/-- Two successful seizure legs for the same account and market reconcile without
netting the collateral against the debt. The second leg receives the first leg's cache. -/
theorem same_market_cleanup_reconciles {n : Nat} (envSupply envDebt : Env)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hInv : PoolInv c) (hValue : ValueCeil c)
    (supplyShares debtShares : Std.I128)
    (hSupply : supplyShares.val = (book i).1) (hDebt : debtShares.val = (book i).2)
    (afterSupply afterDebt : types.pool.MarketStateSnapshot)
    (hRunSupply : seizeWithLoad envSupply ⟨c.hub_asset, .Deposit, ⟨supplyShares⟩⟩ (ok c) = ok afterSupply)
    (hRunDebt : seizeWithLoad envDebt ⟨c.hub_asset, .Borrow, ⟨debtShares⟩⟩
      (ok (seizeCache c afterSupply)) = ok afterDebt) :
    let final := seizeCache (seizeCache c afterSupply) afterDebt
    afterDebt = snapOf final ∧ PoolInv final ∧ ValueCeil final ∧
      SharesReconcile final (Function.update book i (0, 0)) ∧
      final.cash = c.cash ∧ final.supplied = c.supplied ∧
      final.revenue.val = c.revenue.val + (book i).1 ∧
      final.borrowed.val = c.borrowed.val - (book i).2 := by
  obtain ⟨_, hMidInv, hMidValue, hMidBook, hMidSupply, _⟩ :=
    seize_reconciles envSupply ⟨c.hub_asset, .Deposit, ⟨supplyShares⟩⟩ c book i
      hBook hInv hValue hSupply afterSupply hRunSupply
  obtain ⟨hRevenue, hBorrowed⟩ := hMidSupply rfl
  have hDebtInput : debtShares.val = (Function.update book i (0, (book i).2) i).2 := by
    rwa [Function.update_self]
  obtain ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook, _, hFinalDebt⟩ :=
    seize_reconciles envDebt ⟨c.hub_asset, .Borrow, ⟨debtShares⟩⟩ (seizeCache c afterSupply)
      (Function.update book i (0, (book i).2)) i hMidBook hMidInv hMidValue hDebtInput
      afterDebt hRunDebt
  obtain ⟨hDebtDelta, hRevenueSame, _⟩ := hFinalDebt rfl
  simp only [Function.update_self] at hDebtDelta hFinalBook
  rw [Function.update_idem] at hFinalBook
  exact ⟨hSnapshot, hFinalInv, hFinalValue, hFinalBook, rfl, rfl,
    by rw [hRevenueSame, hRevenue], by rw [hDebtDelta, hBorrowed]⟩

private def sevenDecimalParams : types.pool.MarketParams where
  max_borrow_rate := 1000000000000000000000000000#i128
  base_borrow_rate := 20000000000000000000000000#i128
  slope1 := 40000000000000000000000000#i128
  slope2 := 80000000000000000000000000#i128
  slope3 := 160000000000000000000000000#i128
  mid_utilization := 400000000000000000000000000#i128
  optimal_utilization := 800000000000000000000000000#i128
  max_utilization := 950000000000000000000000000#i128
  reserve_factor := 1000#i128
  is_flashloanable := true
  flashloan_fee := 50#u32
  asset_id := 0
  asset_decimals := 7#u32

private def settlementExample : market_cache.Cache where
  env := ()
  hub_asset := ⟨1#u32, 0⟩
  params := sevenDecimalParams
  last_timestamp := 0#u64
  current_timestamp := 0#u64
  supplied := 400000000000000000000#i128
  borrowed := 200000000000000000000#i128
  revenue := 0#i128
  supply_index := 1000000000000000000000000000#i128
  borrow_index := 1000000000000000000000000000#i128
  cash := 2#i128

/-- Two positive settlements against one seven-decimal position, with a partial
repayment followed by a full debt close. -/
theorem net_settle_trace_two_positive :
    let book : AccountShareBook 1 := fun _ => (400000000000000000000, 200000000000000000000)
    ∃ final finalBook,
      NetSettleTrace settlementExample book [1, 1] final finalBook ∧
      SharesReconcile settlementExample book ∧ SharesReconcile final finalBook ∧
      finalBook 0 = (200000000000000000000, 0) := by
  intro book
  let c := settlementExample
  let r1 : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot :=
    (⟨⟨300000000000000000000#i128⟩, ⟨100000000000000000000#i128⟩, indexOf c, 1#i128⟩,
      snapOf { c with supplied := 300000000000000000000#i128, borrowed := 100000000000000000000#i128 })
  let c1 := netSettleCache c r1.2
  let b1 := Function.update book 0 (settlementShares r1.1)
  let r2 : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot :=
    (⟨⟨200000000000000000000#i128⟩, ⟨0#i128⟩, indexOf c1, 1#i128⟩,
      snapOf { c1 with supplied := 200000000000000000000#i128, borrowed := 0#i128 })
  let c2 := netSettleCache c1 r2.2
  let b2 := Function.update b1 0 (settlementShares r2.1)
  refine ⟨c2, b2, ?_, ?_, ?_, by rfl⟩
  · exact .cons 0 () ⟨c.hub_asset, 1#i128, ⟨c.supplied⟩, ⟨c.borrowed⟩⟩ r1
      rfl rfl rfl (by cbv)
      (.cons 0 () ⟨c1.hub_asset, 1#i128, ⟨c1.supplied⟩, ⟨c1.borrowed⟩⟩ r2
        rfl rfl rfl (by cbv) (.nil c2 b2))
  · constructor
    · norm_num [book, settlementExample, Fin.sum_univ_one]
    · norm_num [book, settlementExample, Fin.sum_univ_one]
    · intro i
      exact ⟨by decide, by decide⟩
  · constructor
    · norm_num [b2, c2, c1, c, r2, netSettleCache, snapOf, settlementShares,
        settlementExample, Fin.sum_univ_one]
    · norm_num [b2, c2, c1, c, r2, netSettleCache, snapOf, settlementShares,
        settlementExample, Fin.sum_univ_one]
    · intro i
      have : i = 0 := Subsingleton.elim _ _
      subst i
      exact ⟨by decide, by decide⟩

end PoolAeneas.Proofs
