import Lake
open Lake DSL

package lending_supply

require soroban_lean from git
  (get_config? sorobanLeanGit |>.getD "") @ "681b149eb63acc88f7688628dc5cf112d15c0900"

@[default_target]
lean_lib LendingSupply where
  roots := #[`ReceiptSubtraction, `BalanceRequest, `TransferRequest, `SacSupply,
    `ReceiptEncoding, `SupplyReceiptComposition, `SupplyActionMap, `SupplyActionReturn,
    `SupplyEntryVector, `SupplyActionAppend, `SupplyLoopExit, `SupplyExport, `SupplyAggregation, `SupplyAggregationInit, `SupplyCursor, `SupplyPaymentIterator, `SupplyPaymentTuple, `SupplyPaymentDecoder,
    `ThreeWordCopy, `ContractError,
    `I128Order, `SacPayout, `PoolSupplyDispatch, `OwnerStorage, `OwnerOfEntry, `SupplyPause, `PauseStorage,
    `PauseReader, `PauseKeyVector, `PauseSymbol, `PauseKeyBuilder, `SupplyPaused,
    `SupplyUnpaused, `SupplyAuthorization, `SupplyFlashSymbol, `SupplyFlashVector, `SupplyFlashRecord,
    `SupplyFlashBuilder, `SupplyFlashRead, `FlashOngoingReject, `SupplyPublicUnpaused, `SupplyPublicBatch, `SupplyPrepared, `SupplyWrongPaymentArity]

lean_lib LendingControllerViews where
  roots := #[`PublicExportArity, `ResolvePinnedWasm, `AppVersionRead, `AppVersionKey, `AppVersionEndpoint, `AppVersionRelease]

lean_lib LendingPositionNft where
  roots := #[`TotalSupplyReturn]

lean_lib LendingAccountIdDecoder where
  roots := #[`AccountIdDecoder]

lean_lib LendingWithdraw where
  roots := #[`PoolRequest, `PoolDispatch, `PoolWithdrawPayout, `ResultGuard, `PoolWithdrawDebit]

lean_lib LendingPoolPayout where
  roots := #[`PoolPayoutAmount, `PoolPayout]

lean_lib LendingRepay where
  roots := #[`ControllerRepayEntry, `RepayMeasuredHandoff, `PoolRepayRefund, `PoolRepayLoopPayout,
    `RepaySacCallsShape, `RepaySacCalls, `RepaySacBalanceDecoder, `RepaySacBalanceEntry,
    `RepaySacBalanceImport, `RepaySacBalanceFinish, `RepaySacTransfer]

lean_lib LendingLiquidation where
  roots := #[`LiquidationEntry, `CreditReceiver]

lean_lib LendingStrategy where
  roots := #[`PoolStrategy, `SwapGuard]

lean_lib LendingConfig where
  roots := #[`SpokeStorage, `SpokeMap]

lean_lib LendingPoolEndpoints where
  roots := #[`MarketTtl, `ReservesHost, `MarketTtlLinked, `ReservesResult,
    `ReservesRead, `ReservesUnpack, `ReservesMarshal, `ReservesTypedUnpack, `PoolU64Result,
    `PoolSupplyShares, `PoolSupplyCash, `PoolSupplyTypedRefinement, `PoolSupplyCeiling, `PoolHalfUpArithmetic, `PoolHalfUpValuation,
    `PoolHalfUpExecution, `PoolHalfUpHost, `PoolMarketCommit, `PoolFlashMinimum]

/-- Generated only by `run.sh --draft-all`; imports every statically clean draft module. -/
lean_lib LendingDraftAll where
  -- DRAFT_ALL_ROOTS: run.sh replaces this placeholder in its temporary workspace.
  roots := #[`LendingDraftAll]
