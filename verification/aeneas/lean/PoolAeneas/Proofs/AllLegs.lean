import PoolAeneas.Proofs.Reconciliation
import PoolAeneas.Proofs.NegativeInputs
import PoolAeneas.Proofs.NoFit

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

namespace PoolAeneas.Proofs

/-! Reconciliation at each extracted accounting leg. A book contains every account in
one market; the controller must persist the returned position for these results to
apply to production storage. The cache supplied here is the synced cache used by the leg. -/

/-- Supply creates exactly as many account shares as the pool adds, and cash rises by
the measured token amount. -/
theorem supply_reconciles {n : Nat} (env : Env) (entry : types.pool.PoolSupplyEntry)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hSync : ops.synced_market env entry.action.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val = (book i).1)
    (r : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (hRun : ops.supply.apply env entry = ok r) :
    ∃ c' : market_cache.Cache,
      r.2 = snapOf c' ∧ PoolInv c' ∧
      SharesReconcile c' (Function.update book i
        (r.1.position.scaled_amount.val, (book i).2)) ∧
      c'.cash.val = c.cash.val + r.1.actual_amount.val := by
  obtain ⟨hAmountFit, hMintFit⟩ := supply_fit_of_ok env entry c hSync hInv hDecimals r hRun
  obtain ⟨_, _, minted, c', _, hMint0, _, _, hNewPosition, hActual, _, _, hSnap,
    hInv', hTotal, hCash, hCache, _⟩ :=
    supply_apply_spec env entry c hSync hInv hDecimals hAmountFit hMintFit r hRun
  refine ⟨c', hSnap, hInv', ?_, by rw [hActual]; exact hCash⟩
  apply hBook.update i (r.1.position.scaled_amount.val, (book i).2) ⟨by rw [hNewPosition, hPosition]; have := (hBook.nonnegative i).1; omega,
    (hBook.nonnegative i).2⟩
  · rw [hTotal, hNewPosition, hPosition]
    have hRevenue : c'.revenue = c.revenue := by rw [hCache]
    rw [hRevenue]
    omega
  · have hBorrowed : c'.borrowed = c.borrowed := by rw [hCache]
    rw [hBorrowed]
    omega

/-- Borrow creates exactly as many account debt shares as the pool adds, and
cash falls by the amount sent to the borrower. -/
theorem borrow_reconciles {n : Nat} (env : Env) (entry : types.pool.PoolBorrowEntry)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hSync : ops.synced_market env entry.action.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val = (book i).2)
    (r : ops.borrow.BorrowOutcome) (hRun : ops.borrow.accounting env entry = ok r) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
      SharesReconcile r.cache (Function.update book i
        ((book i).1, r.mutation.position.scaled_amount.val)) ∧
      r.cache.cash.val = c.cash.val - r.mutation.actual_amount.val := by
  have hAmountFit := borrow_fit_of_ok env entry c hSync hDecimals r hRun
  obtain ⟨_, _, _, _, minted, _, hMint0, hNewPosition, hActual, _, _, hSnap,
    hInv', hTotal, hCash, hCache, _, _⟩ :=
    borrow_accounting_spec env entry c hSync hInv hDecimals hAmountFit r hRun
  refine ⟨hSnap, hInv', ?_, by rw [hActual]; exact hCash⟩
  apply hBook.update i ((book i).1, r.mutation.position.scaled_amount.val) ⟨(hBook.nonnegative i).1,
    by rw [hNewPosition, hPosition]; have := (hBook.nonnegative i).2; omega⟩
  · have hSupplied : r.cache.supplied = c.supplied := by rw [hCache]
    have hRevenue : r.cache.revenue = c.revenue := by rw [hCache]
    rw [hSupplied, hRevenue]
    omega
  · rw [hTotal, hNewPosition, hPosition]
    omega

/-- Repayment removes exactly the account debt shares burned by the pool. The
cash credit is the accepted repayment, excluding the refund. -/
theorem repay_reconciles {n : Nat} (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book) (hSync : ops.synced_market env action.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hPosition : action.position.scaled_amount.val = (book i).2)
    (r : ops.repay.RepayOutcome) (hRun : ops.repay.accounting env action = ok r) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
      SharesReconcile r.cache (Function.update book i
        ((book i).1, r.mutation.position.scaled_amount.val)) ∧
      r.cache.cash.val = c.cash.val + r.mutation.actual_amount.val ∧
      action.amount.val = r.mutation.actual_amount.val + r.overpayment.val := by
  have hFit := repay_fit_of_ok env action c hSync r hRun
  obtain ⟨_, _, _, _, hRefund, hNew0, _, _, _, _, _, _, hSnap, hInv', hTotal,
    hCash, hCache⟩ :=
    repay_accounting_spec env action c hSync hInv hDecimals hFit r hRun
  refine ⟨hSnap, hInv', ?_, hCash, by omega⟩
  apply hBook.update i ((book i).1, r.mutation.position.scaled_amount.val) ⟨(hBook.nonnegative i).1, hNew0⟩
  · have hSupplied : r.cache.supplied = c.supplied := by rw [hCache]
    have hRevenue : r.cache.revenue = c.revenue := by rw [hCache]
    rw [hSupplied, hRevenue]
    omega
  · rw [hTotal, hPosition]
    omega

/-- Recapitalization changes cash only, leaving all account shares and both
market share totals unchanged. -/
theorem recapitalize_reconciles {n : Nat} (env : Env) (key : types.pool.HubAssetKey)
    (amount : Std.I128) (c : market_cache.Cache) (book : AccountShareBook n)
    (hBook : SharesReconcile c book) (hSync : ops.synced_market env key = ok c)
    (hInv : PoolInv c) (r : ops.recapitalize.RecapitalizationOutcome)
    (hRun : ops.recapitalize.accounting env key amount = ok r) :
    SharesReconcile r.cache book ∧ PoolInv r.cache ∧
      r.cache.cash.val = c.cash.val + r.mutation.actual_amount.val ∧
      amount.val = r.mutation.actual_amount.val + r.refund.val := by
  obtain ⟨_, _, _, _, hRefund, hCash, hCache, hInv'⟩ :=
    recapitalize_accounting_spec env key amount c hSync hInv r hRun
  refine ⟨?_, hInv', hCash, by omega⟩
  have hSupply : r.cache.supplied = c.supplied := by rw [hCache]
  have hRevenue : r.cache.revenue = c.revenue := by rw [hCache]
  have hDebt : r.cache.borrowed = c.borrowed := by rw [hCache]
  exact ⟨by rw [hSupply, hRevenue]; exact hBook.supply,
    by rw [hDebt]; exact hBook.debt, hBook.nonnegative⟩

/-- Claiming protocol revenue burns equal supply and revenue shares, so no
account share changes. Cash falls by the amount actually transferred. -/
theorem revenue_reconciles {n : Nat} (env : Env) (key : types.pool.HubAssetKey)
    (c : market_cache.Cache) (book : AccountShareBook n)
    (hBook : SharesReconcile c book) (hSync : ops.synced_market env key = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 27)
    (hValue : ValueCeil c)
    (r : ops.revenue.RevenueOutcome) (hRun : ops.revenue.accounting env key = ok r) :
    SharesReconcile r.cache book ∧ PoolInv r.cache ∧
      r.cache.cash.val = c.cash.val - r.mutation.actual_amount.val := by
  have hFit := hValue.revenue_fits hInv.shares (by have := hInv.si_lo; omega)
  obtain ⟨T, c1, _, hClaim, _, _, _, hCash, hCache, hInv', _⟩ :=
    revenue_accounting_spec env key c hSync hInv hDecimals hFit r hRun
  obtain ⟨_, _, hAmt0, _, _, hZeroCase, hPositiveCase⟩ := hClaim
  have hC1 : c1.cash = c.cash ∧ c1.borrowed = c.borrowed := by
    by_cases hZero : r.mutation.actual_amount.val = 0
    · rw [hZeroCase hZero]
      exact ⟨rfl, rfl⟩
    · obtain ⟨_, _, _, _, _, hEq, _, _, _⟩ := hPositiveCase (by omega)
      rw [hEq]
      exact ⟨rfl, rfl⟩
  have hShares : c1.supplied.val - c1.revenue.val = c.supplied.val - c.revenue.val := by
    by_cases hZero : r.mutation.actual_amount.val = 0
    · have hEq : c1 = c := hZeroCase hZero
      rw [hEq]
    · obtain ⟨burned, _, _, hRev, hSup, _, _, _, _⟩ := hPositiveCase (by omega)
      omega
  have hSupply : r.cache.supplied = c1.supplied := by rw [hCache]
  have hRevenue : r.cache.revenue = c1.revenue := by rw [hCache]
  have hDebt : r.cache.borrowed = c.borrowed := by rw [hCache, hC1.2]
  refine ⟨?_, hInv', by rw [hCash, hC1.1]⟩
  constructor
  · rw [hSupply, hRevenue]
    have := hBook.supply
    omega
  · rw [hDebt]
    exact hBook.debt
  · exact hBook.nonnegative

/-- Normal and liquidation-mode withdrawals both remove exactly the shares
returned to the controller. Liquidation fee shares enter supply and revenue
equally; cash falls only by the net token transfer. -/
theorem withdraw_reconciles {n : Nat} (env : Env) (isLiquidation : Bool)
    (entry : types.pool.PoolWithdrawEntry) (c : market_cache.Cache)
    (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book)
    (hSync : ops.synced_market env entry.action.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hPosition : entry.action.position.scaled_amount.val = (book i).1)
    (r : ops.withdraw.WithdrawOutcome)
    (hRun : ops.withdraw.accounting env isLiquidation entry = ok r) :
    r.snapshot = snapOf r.cache ∧ PoolInv r.cache ∧
      SharesReconcile r.cache (Function.update book i
        (r.mutation.position.scaled_amount.val, (book i).2)) ∧
      r.cache.cash.val = c.cash.val - r.net_transfer.val := by
  have hFit := withdraw_fit_of_ok env isLiquidation entry c hSync r hRun
  have hSpec := withdraw_accounting_spec env isLiquidation entry c hSync hInv hDecimals hFit r hRun
  dsimp only at hSpec
  obtain ⟨_, _, _, _, _, hNew0, _, _, _, _, _, _, _, _, _, _, _, hSnap, hInv', _,
    ⟨feeShares, _, _, _, hTotal, hRevenue⟩, hCash, hCache⟩ := hSpec
  refine ⟨hSnap, hInv', ?_, hCash⟩
  apply hBook.update i (r.mutation.position.scaled_amount.val, (book i).2)
    ⟨hNew0, (hBook.nonnegative i).2⟩
  · rw [hTotal, hRevenue, hPosition]
    omega
  · have hDebt : r.cache.borrowed = c.borrowed := by rw [hCache]
    rw [hDebt]
    omega

/-- Strategy borrowing mints the same debt shares in the account and market.
Fee shares enter supply and revenue equally, and cash pays only amount received. -/
theorem strategy_reconciles {n : Nat} (env : Env) (action : types.pool.PoolAction)
    (chargeFee : Bool) (c : market_cache.Cache) (book : AccountShareBook n) (i : Fin n)
    (hBook : SharesReconcile c book)
    (hSync : ops.synced_market env action.hub_asset = ok c)
    (hInv : PoolInv c) (hParams : ParamsOk c)
    (hPosition : action.position.scaled_amount.val = (book i).2)
    (r : ops.strategy.StrategyOutcome)
    (hRun : ops.strategy.accounting env action chargeFee = ok r) :
    PoolInv r.cache ∧
      SharesReconcile r.cache (Function.update book i
        ((book i).1, r.mutation.position.scaled_amount.val)) ∧
      r.cache.cash.val = c.cash.val - r.mutation.amount_received.val := by
  have hAmountFit := strategy_fit_of_ok env action chargeFee c hSync hParams.1 r hRun
  obtain ⟨_, _, _, _, _, _, minted, _, hMint0, hNewPosition, _, hReceived,
    _, _, hInv', hDebtTotal, ⟨feeShares, _, _, hRevenue, hSupply⟩, hCash, hCache, _⟩ :=
    strategy_accounting_spec env action chargeFee c hSync hInv hParams hAmountFit r hRun
  refine ⟨hInv', ?_, by rw [hCash, hReceived]⟩
  apply hBook.update i ((book i).1, r.mutation.position.scaled_amount.val)
    ⟨(hBook.nonnegative i).1,
      by rw [hNewPosition, hPosition]; have := (hBook.nonnegative i).2; omega⟩
  · rw [hSupply, hRevenue]
    omega
  · rw [hDebtTotal, hNewPosition, hPosition]
    omega

/-- Market-wise reconciliation for a finite collection of markets. Each book
must represent every account in its market. -/
def MarketsReconcile {markets accounts : Nat}
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts) : Prop :=
  ∀ market, SharesReconcile (caches market) (books market)

/-- A newly created account starts with zero shares in every existing market. -/
theorem MarketsReconcile.append_zero {markets accounts : Nat}
    {caches : Fin markets → market_cache.Cache}
    {books : Fin markets → AccountShareBook accounts}
    (hAll : MarketsReconcile caches books) :
    MarketsReconcile caches (fun market => Fin.snoc (books market) (0, 0)) := by
  intro market
  exact (hAll market).append_zero

/-- A verified mutation of one market cannot disturb accounting in the others
when their caches and account books are unchanged. -/
theorem MarketsReconcile.update {markets accounts : Nat}
    {caches : Fin markets → market_cache.Cache}
    {books : Fin markets → AccountShareBook accounts}
    (hAll : MarketsReconcile caches books) (market : Fin markets)
    (cache' : market_cache.Cache) (book' : AccountShareBook accounts)
    (hLocal : SharesReconcile cache' book') :
    MarketsReconcile (Function.update caches market cache')
      (Function.update books market book') := by
  intro other
  by_cases hSame : other = market
  · subst other
    simpa using hLocal
  · simpa only [Function.update_of_ne hSame] using hAll other

/-- A transfer-mode liquidation can repay one market and withdraw collateral
from another without disturbing any third market's account book. The two pool
legs are extracted; controller routing and storage commits are separate gates. -/
theorem transfer_liquidation_two_market_reconciles {markets accounts : Nat}
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (hAll : MarketsReconcile caches books)
    (debtMarket collateralMarket : Fin markets) (hDistinct : debtMarket ≠ collateralMarket)
    (account : Fin accounts)
    (repayEnv withdrawEnv : Env) (repayAction : types.pool.PoolAction)
    (withdrawEntry : types.pool.PoolWithdrawEntry)
    (repay : ops.repay.RepayOutcome) (withdraw : ops.withdraw.WithdrawOutcome)
    (hRepaySync : ops.synced_market repayEnv repayAction.hub_asset = ok (caches debtMarket))
    (hWithdrawSync : ops.synced_market withdrawEnv withdrawEntry.action.hub_asset =
      ok (caches collateralMarket))
    (hDebtInv : PoolInv (caches debtMarket))
    (hCollateralInv : PoolInv (caches collateralMarket))
    (hDebtDecimals : (caches debtMarket).params.asset_decimals.val ≤ 18)
    (hCollateralDecimals : (caches collateralMarket).params.asset_decimals.val ≤ 18)
    (hDebtPosition : repayAction.position.scaled_amount.val = (books debtMarket account).2)
    (hCollateralPosition : withdrawEntry.action.position.scaled_amount.val =
      (books collateralMarket account).1)
    (hRepay : ops.repay.accounting repayEnv repayAction = ok repay)
    (hWithdraw : ops.withdraw.accounting withdrawEnv true withdrawEntry = ok withdraw) :
    let debtBook := Function.update (books debtMarket) account
      ((books debtMarket account).1, repay.mutation.position.scaled_amount.val)
    let collateralBook := Function.update (books collateralMarket) account
      (withdraw.mutation.position.scaled_amount.val, (books collateralMarket account).2)
    MarketsReconcile
      (Function.update (Function.update caches debtMarket repay.cache) collateralMarket withdraw.cache)
      (Function.update (Function.update books debtMarket debtBook) collateralMarket collateralBook) ∧
    (Function.update (Function.update caches debtMarket repay.cache)
      collateralMarket withdraw.cache) debtMarket = repay.cache ∧
    (Function.update (Function.update caches debtMarket repay.cache)
      collateralMarket withdraw.cache) collateralMarket = withdraw.cache ∧
    repay.cache.cash.val = (caches debtMarket).cash.val + repay.mutation.actual_amount.val ∧
    withdraw.cache.cash.val = (caches collateralMarket).cash.val - withdraw.net_transfer.val := by
  dsimp only
  obtain ⟨_, _, hDebtBook, hDebtCash, _⟩ :=
    repay_reconciles repayEnv repayAction (caches debtMarket) (books debtMarket) account
      (hAll debtMarket) hRepaySync hDebtInv hDebtDecimals hDebtPosition repay hRepay
  obtain ⟨_, _, hCollateralBook, hCollateralCash⟩ :=
    withdraw_reconciles withdrawEnv true withdrawEntry (caches collateralMarket)
      (books collateralMarket) account (hAll collateralMarket) hWithdrawSync
      hCollateralInv hCollateralDecimals hCollateralPosition withdraw hWithdraw
  exact ⟨(hAll.update debtMarket repay.cache _ hDebtBook).update collateralMarket
    withdraw.cache _ hCollateralBook, by simp [Function.update_of_ne hDistinct],
    by simp, hDebtCash, hCollateralCash⟩

/-- Repayment retains market parameters, including the asset-decimal bound
needed by a subsequent same-market liquidation withdrawal. -/
theorem repay_preserves_params (env : Env) (action : types.pool.PoolAction)
    (c : market_cache.Cache) (r : ops.repay.RepayOutcome)
    (hSync : ops.synced_market env action.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hRun : ops.repay.accounting env action = ok r) :
    r.cache.params = c.params := by
  have hFit := repay_fit_of_ok env action c hSync r hRun
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, hCache⟩ :=
    repay_accounting_spec env action c hSync hInv hDecimals hFit r hRun
  rw [hCache.2]

/-- Transfer-mode liquidation can repay and withdraw the same market in
sequence. The withdrawal sees the repaid cache, so its debt-share total and
cash credit are retained while its supply shares and net cash payout change. -/
theorem transfer_liquidation_same_market_reconciles {accounts : Nat}
    (c : market_cache.Cache) (book : AccountShareBook accounts)
    (account : Fin accounts)
    (repayEnv withdrawEnv : Env) (repayAction : types.pool.PoolAction)
    (withdrawEntry : types.pool.PoolWithdrawEntry)
    (repay : ops.repay.RepayOutcome) (withdraw : ops.withdraw.WithdrawOutcome)
    (hBook : SharesReconcile c book)
    (hRepaySync : ops.synced_market repayEnv repayAction.hub_asset = ok c)
    (hWithdrawSync : ops.synced_market withdrawEnv withdrawEntry.action.hub_asset =
      ok repay.cache)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hDebtPosition : repayAction.position.scaled_amount.val = (book account).2)
    (hCollateralPosition : withdrawEntry.action.position.scaled_amount.val =
      (book account).1)
    (hRepay : ops.repay.accounting repayEnv repayAction = ok repay)
    (hWithdraw : ops.withdraw.accounting withdrawEnv true withdrawEntry = ok withdraw) :
    withdraw.snapshot = snapOf withdraw.cache ∧ PoolInv withdraw.cache ∧
    SharesReconcile withdraw.cache
      (Function.update book account
        (withdraw.mutation.position.scaled_amount.val,
          repay.mutation.position.scaled_amount.val)) ∧
    repay.cache.cash.val = c.cash.val + repay.mutation.actual_amount.val ∧
    withdraw.cache.cash.val =
      c.cash.val + repay.mutation.actual_amount.val - withdraw.net_transfer.val ∧
    repayAction.amount.val = repay.mutation.actual_amount.val + repay.overpayment.val := by
  obtain ⟨_, hRepayInv, hRepayBook, hRepayCash, hRepayRefund⟩ :=
    repay_reconciles repayEnv repayAction c book account hBook hRepaySync
      hInv hDecimals hDebtPosition repay hRepay
  have hParams := repay_preserves_params repayEnv repayAction c repay
    hRepaySync hInv hDecimals hRepay
  have hDecAfter : repay.cache.params.asset_decimals.val ≤ 18 := by
    rw [hParams]; exact hDecimals
  have hPositionAfter : withdrawEntry.action.position.scaled_amount.val =
      ((Function.update book account
        ((book account).1, repay.mutation.position.scaled_amount.val)) account).1 := by
    simpa using hCollateralPosition
  obtain ⟨hSnapshot, hWithdrawInv, hWithdrawBook, hWithdrawCash⟩ :=
    withdraw_reconciles withdrawEnv true withdrawEntry repay.cache
      (Function.update book account
        ((book account).1, repay.mutation.position.scaled_amount.val)) account
      hRepayBook hWithdrawSync hRepayInv hDecAfter hPositionAfter withdraw hWithdraw
  refine ⟨hSnapshot, hWithdrawInv, ?_, hRepayCash, ?_, hRepayRefund⟩
  · simpa [Function.update] using hWithdrawBook
  · rw [hWithdrawCash, hRepayCash]

/-- Credit liquidation on distinct debt and collateral markets composes the
extracted repayment with fee-share seizure. Debt-market cash rises by the
accepted repayment; crediting collateral shares moves no collateral cash. -/
theorem credit_liquidation_two_market_reconciles {markets accounts : Nat}
    (caches : Fin markets → market_cache.Cache)
    (books : Fin markets → AccountShareBook accounts)
    (hAll : MarketsReconcile caches books)
    (debtMarket collateralMarket : Fin markets)
    (hMarkets : debtMarket ≠ collateralMarket)
    (debtor receiver : Fin accounts) (hAccounts : debtor ≠ receiver)
    (repayEnv : Env) (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome)
    (collateralKey : types.pool.HubAssetKey)
    (fee : Std.I128) (seized credited : Int)
    (snapshot : types.pool.MarketStateSnapshot)
    (hRepaySync : ops.synced_market repayEnv repayAction.hub_asset =
      ok (caches debtMarket))
    (hDebtInv : PoolInv (caches debtMarket))
    (hDebtDecimals : (caches debtMarket).params.asset_decimals.val ≤ 18)
    (hDebtPosition : repayAction.position.scaled_amount.val =
      (books debtMarket debtor).2)
    (hRepay : ops.repay.accounting repayEnv repayAction = ok repay)
    (hCollateralInv : PoolInv (caches collateralMarket))
    (hCollateralValue : ValueCeil (caches collateralMarket))
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited)
    (hHeld : seized ≤ (books collateralMarket debtor).1)
    (hSeize : seizeWithLoad () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok (caches collateralMarket)) = ok snapshot) :
    ∃ collateralCache : market_cache.Cache,
      snapshot = snapOf collateralCache ∧
      PoolInv repay.cache ∧ PoolInv collateralCache ∧
      MarketsReconcile
        (Function.update (Function.update caches debtMarket repay.cache)
          collateralMarket collateralCache)
        (Function.update
          (Function.update books debtMarket
            (Function.update (books debtMarket) debtor
              ((books debtMarket debtor).1,
                repay.mutation.position.scaled_amount.val)))
          collateralMarket
            (Function.update
              (Function.update (books collateralMarket) debtor
                ((books collateralMarket debtor).1 - seized,
                 (books collateralMarket debtor).2))
              receiver
                ((books collateralMarket receiver).1 + credited,
                 (books collateralMarket receiver).2))) ∧
      (Function.update (Function.update caches debtMarket repay.cache)
        collateralMarket collateralCache) debtMarket = repay.cache ∧
      (Function.update (Function.update caches debtMarket repay.cache)
        collateralMarket collateralCache) collateralMarket = collateralCache ∧
      repay.cache.cash.val =
        (caches debtMarket).cash.val + repay.mutation.actual_amount.val ∧
      collateralCache.cash = (caches collateralMarket).cash := by
  obtain ⟨_, hRepayInv, hDebtShares, hDebtCash, _⟩ :=
    repay_reconciles repayEnv repayAction (caches debtMarket)
      (books debtMarket) debtor (hAll debtMarket) hRepaySync hDebtInv
      hDebtDecimals hDebtPosition repay hRepay
  obtain ⟨_, collateralCache, hSnapshot, hCollateralInv', hCash, hDeposit, _⟩ :=
    seize_with_load_spec () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok (caches collateralMarket)) (caches collateralMarket) rfl
      hCollateralInv hCollateralValue.supply_value_fits snapshot hSeize
  obtain ⟨hRevenue, hCache⟩ := hDeposit rfl
  have hSupply : collateralCache.supplied = (caches collateralMarket).supplied := by
    rw [hCache]
  have hDebt : collateralCache.borrowed = (caches collateralMarket).borrowed := by
    rw [hCache]
  have hCreditShares := credit_liquidation_reconciles
    (caches collateralMarket) collateralCache (books collateralMarket)
    debtor receiver hAccounts seized credited fee.val (hAll collateralMarket)
    hSplit hCredited hHeld hSupply hDebt hRevenue hCash
  exact ⟨collateralCache, hSnapshot, hRepayInv, hCollateralInv',
    (hAll.update debtMarket repay.cache _ hDebtShares).update
      collateralMarket collateralCache _ hCreditShares.1,
    by simp [Function.update_of_ne hMarkets], by simp, hDebtCash, hCash⟩

/-- When repayment and credit seizure target the same market, seizure runs on
the repaid cache and its snapshot is the final pool state. Debt-share burn,
two-account supply transfer, fee revenue, and cash credit compose exactly. -/
theorem credit_liquidation_same_market_reconciles {accounts : Nat}
    (c : market_cache.Cache) (book : AccountShareBook accounts)
    (debtor receiver : Fin accounts) (hAccounts : debtor ≠ receiver)
    (repayEnv : Env) (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome)
    (collateralKey : types.pool.HubAssetKey)
    (fee : Std.I128) (seized credited : Int)
    (snapshot : types.pool.MarketStateSnapshot)
    (hBook : SharesReconcile c book)
    (hSync : ops.synced_market repayEnv repayAction.hub_asset = ok c)
    (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hDebtPosition : repayAction.position.scaled_amount.val = (book debtor).2)
    (hRepay : ops.repay.accounting repayEnv repayAction = ok repay)
    (hSplit : seized = credited + fee.val)
    (hCredited : 0 ≤ credited) (hHeld : seized ≤ (book debtor).1)
    (hSeize : seizeWithLoad () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok repay.cache) = ok snapshot) :
    ∃ finalCache : market_cache.Cache,
      snapshot = snapOf finalCache ∧ PoolInv finalCache ∧
      SharesReconcile finalCache
        (Function.update
          (Function.update
            (Function.update book debtor
              ((book debtor).1, repay.mutation.position.scaled_amount.val))
            debtor
              ((book debtor).1 - seized,
               repay.mutation.position.scaled_amount.val))
          receiver
            ((book receiver).1 + credited, (book receiver).2)) ∧
      finalCache.cash.val = c.cash.val + repay.mutation.actual_amount.val := by
  obtain ⟨_, hRepayInv, hRepayShares, hRepayCash, _⟩ :=
    repay_reconciles repayEnv repayAction c book debtor hBook hSync hInv
      hDecimals hDebtPosition repay hRepay
  have hFit := repay_fit_of_ok repayEnv repayAction c hSync repay hRepay
  have hRepayValue := repay_keeps_ceiling repayEnv repayAction c hSync hInv
    hDecimals hFit hValue repay hRepay
  obtain ⟨_, finalCache, hSnapshot, hFinalInv, hCash, hDeposit, _⟩ :=
    seize_with_load_spec () ⟨collateralKey, .Deposit, ⟨fee⟩⟩
      (ok repay.cache) repay.cache rfl hRepayInv
      hRepayValue.supply_value_fits snapshot hSeize
  obtain ⟨hRevenue, hCache⟩ := hDeposit rfl
  have hSupply : finalCache.supplied = repay.cache.supplied := by rw [hCache]
  have hDebt : finalCache.borrowed = repay.cache.borrowed := by rw [hCache]
  have hHeld' : seized ≤
      (Function.update book debtor
        ((book debtor).1, repay.mutation.position.scaled_amount.val) debtor).1 := by
    simpa using hHeld
  have hCredit := credit_liquidation_reconciles repay.cache finalCache
    (Function.update book debtor
      ((book debtor).1, repay.mutation.position.scaled_amount.val))
    debtor receiver hAccounts seized credited fee.val hRepayShares
    hSplit hCredited hHeld' hSupply hDebt hRevenue hCash
  refine ⟨finalCache, hSnapshot, hFinalInv, ?_, ?_⟩
  · simpa only [Function.update_self,
      Function.update_of_ne hAccounts.symm] using hCredit.1
  · rw [hCash]
    exact hRepayCash

/-- In the zero-fee credit branch, production skips the collateral pool call.
The debtor-to-receiver share transfer therefore reconciles against the repaid
cache itself; repayment is the only pool cash and debt-total change. -/
theorem credit_liquidation_same_market_no_fee_reconciles {accounts : Nat}
    (c : market_cache.Cache) (book : AccountShareBook accounts)
    (debtor receiver : Fin accounts) (hAccounts : debtor ≠ receiver)
    (repayEnv : Env) (repayAction : types.pool.PoolAction)
    (repay : ops.repay.RepayOutcome) (seized credited : Int)
    (hBook : SharesReconcile c book)
    (hSync : ops.synced_market repayEnv repayAction.hub_asset = ok c)
    (hInv : PoolInv c) (hDecimals : c.params.asset_decimals.val ≤ 18)
    (hDebtPosition : repayAction.position.scaled_amount.val = (book debtor).2)
    (hRepay : ops.repay.accounting repayEnv repayAction = ok repay)
    (hSplit : seized = credited) (hCredited : 0 ≤ credited)
    (hHeld : seized ≤ (book debtor).1) :
    repay.snapshot = snapOf repay.cache ∧ PoolInv repay.cache ∧
    SharesReconcile repay.cache
      (Function.update
        (Function.update book debtor
          ((book debtor).1 - seized,
            repay.mutation.position.scaled_amount.val))
        receiver ((book receiver).1 + credited, (book receiver).2)) ∧
    repay.cache.cash.val = c.cash.val + repay.mutation.actual_amount.val := by
  obtain ⟨hSnapshot, hRepayInv, hRepayShares, hCash, _⟩ :=
    repay_reconciles repayEnv repayAction c book debtor hBook hSync
      hInv hDecimals hDebtPosition repay hRepay
  have hHeld' : seized ≤
      (Function.update book debtor
        ((book debtor).1, repay.mutation.position.scaled_amount.val) debtor).1 := by
    simpa using hHeld
  have hCredit := credit_liquidation_reconciles repay.cache repay.cache
    (Function.update book debtor
      ((book debtor).1, repay.mutation.position.scaled_amount.val))
    debtor receiver hAccounts seized credited 0 hRepayShares
    (by omega) hCredited hHeld' rfl rfl (by omega) rfl
  refine ⟨hSnapshot, hRepayInv, ?_, hCash⟩
  simpa [Function.update, hAccounts, hAccounts.symm] using hCredit.1

/-- Bad-debt cleanup may seize a deposit and a debt position in the same
market. The second seizure must use the first committed cache. After both,
the account has no shares on either side; pool cash does not move. -/
theorem bad_debt_seize_both_sides_same_market_reconciles {accounts : Nat}
    (c : market_cache.Cache) (book : AccountShareBook accounts)
    (account : Fin accounts)
    (deposit debt : types.pool.PoolSeizeEntry)
    (first second : types.pool.MarketStateSnapshot)
    (hBook : SharesReconcile c book)
    (hInv : PoolInv c) (hValue : ValueCeil c)
    (hDepositSide : deposit.side = .Deposit)
    (hDebtSide : debt.side = .Borrow)
    (hDepositShares : deposit.position.scaled_amount.val = (book account).1)
    (hDebtShares : debt.position.scaled_amount.val = (book account).2)
    (hFirst : seizeWithLoad () deposit (ok c) = ok first)
    (hSecond : seizeWithLoad () debt (ok (seizeCache c first)) = ok second) :
    let c1 := seizeCache c first
    let c2 := seizeCache c1 second
    first = snapOf c1 ∧ second = snapOf c2 ∧
    PoolInv c2 ∧ ValueCeil c2 ∧
    SharesReconcile c2 (Function.update book account (0, 0)) ∧
    c2.cash = c.cash ∧
    c2.revenue.val = c.revenue.val + (book account).1 ∧
    c2.borrowed.val = c.borrowed.val - (book account).2 ∧
    c2.supply_index.val ≤ c1.supply_index.val := by
  let c1 := seizeCache c first
  let c2 := seizeCache c1 second
  have hFirstShares : deposit.position.scaled_amount.val =
      match deposit.side with | .Deposit => (book account).1 | .Borrow => (book account).2 := by
    rw [hDepositSide]; exact hDepositShares
  obtain ⟨hFirstSnap, hFirstInv, hFirstValue, hFirstBook, hFirstDeposit, _⟩ :=
    seize_reconciles () deposit c book account hBook hInv hValue
      hFirstShares first hFirst
  have hDebtShares1 : debt.position.scaled_amount.val =
      ((Function.update book account (0, (book account).2)) account).2 := by
    simpa using hDebtShares
  have hSecondShares : debt.position.scaled_amount.val =
      match debt.side with
      | .Deposit => ((Function.update book account (0, (book account).2)) account).1
      | .Borrow => ((Function.update book account (0, (book account).2)) account).2 := by
    rw [hDebtSide]; exact hDebtShares1
  obtain ⟨hSecondSnap, hSecondInv, hSecondValue, hSecondBook, _, hSecondDebt⟩ :=
    seize_reconciles () debt c1
      (Function.update book account (0, (book account).2)) account
      (by simpa only [hDepositSide] using hFirstBook) hFirstInv hFirstValue
      hSecondShares second hSecond
  have hDepositEffect := hFirstDeposit hDepositSide
  have hDebtEffect := hSecondDebt hDebtSide
  dsimp only [c1, c2]
  refine ⟨hFirstSnap, hSecondSnap, hSecondInv, hSecondValue,
    ?_, ?_, ?_, ?_, ?_⟩
  · simpa [hDebtSide, c1, c2, Function.update] using hSecondBook
  · rfl
  · have hRevenue1 : c1.revenue.val = c.revenue.val + (book account).1 := hDepositEffect.1
    have hRevenue2 : c2.revenue = c1.revenue := hDebtEffect.2.1
    rw [hRevenue2, hRevenue1]
  · have hBorrowed1 : c1.borrowed = c.borrowed := hDepositEffect.2
    rw [hDebtEffect.1, hBorrowed1]
    simp
  · exact hDebtEffect.2.2

end PoolAeneas.Proofs
