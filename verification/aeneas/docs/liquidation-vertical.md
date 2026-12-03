# Liquidation: Aeneas source vertical and linked boundary

`ControllerAeneas.Proofs.LiquidationVertical` packages the extracted
Controller liquidation proofs into a review-facing source surface. It grants
no whole-endpoint or production-verification credit by itself.

## What release v2.1.0 proves

The [tagged `NormSpec`](https://github.com/XOXNO/rs-lending-xlm/blob/v2.1.0/verification/aeneas/lean/ControllerAeneas/Proofs/RepayPlan.lean#L448-L470)
establishes that `seize_all = true` implies total collateral is below total
debt. The tagged Rust guard also checks positive planned credit and lets
planned credit fall short of the quote by the sum of the USD values of one
native unit per repayment leg. The tagged Rust code scales planned seizures
down for short receipts. The release proof leaves the resulting
collateral-value bound against measured receipts open.
[Tagged `health_after_executed_plan`](https://github.com/XOXNO/rs-lending-xlm/blob/v2.1.0/verification/aeneas/lean/ControllerAeneas/Proofs/HealthAfterPlan.lean#L184-L219)
requires `seize_all = false`. The proofs below describe the working candidate.

## What the candidate establishes for `seize_all`

In the linked model, `funded_credit_seize_all_health` and
`funded_transfer_seize_all_health` prove repayment backing and health at the
same risk check before bad-debt cleanup. Both use the USD credit derived from
the Pool's measured token receipts. The seizure ceiling includes the
configured bonus and valuation rounding. The one-cent cap applies to the
planned repayment quote shortfall. In Transfer mode the net payout bound
also accounts for conversion to native token units.

The public SDK theorem still needs to derive each mode's settlement
premises from a successful call to `invokeSdkLiquidation` and carry the
receipt-backed bound and pre-cleanup health result through to the public
execution trace.

The health conclusion is the computed value for the surviving collateral
and debt. If all weighted collateral is gone and debt remains, health is
zero. The partial-liquidation health-preservation claim is a separate
property. The linked theorems cover a positive or zero seizure proportion
with the same value ceiling. For a zero rounded proportion the computed
maximum bonus is zero. Under the estimator's debt bound, positive weighted
collateral small enough to round the proportion to zero can leave only a
sub-threshold debt tail if the provisional quote falls below collateral.
The estimator raises that quote to the full debt.
`prepared_liquidation_snapshot_quote_inputs` derives the proportion rounding
and maximum bonus from successful extracted snapshot preparation. The linked
planner carries both facts into its seize-all witness.
`linked_liquidation_snapshot_values` uses the cache built by the linked Pool
and oracle reads to derive the exact risk totals for the borrower's position
rows and proves that snapshot preparation returns the same cache. It
derives the estimator's sign, bonus and health consistency bounds. The
linked planner constructs the full estimator domain from those facts, the
numeric limits on the stored spoke configuration and the portfolio debt
bound of `10^36` raw WAD. The extracted curve copies both health thresholds
and converts the stored `u32` bonus factor to basis points exactly.
The extracted curve validator succeeds exactly when the estimator's
configuration premise holds. The extracted spoke administration functions
show that creation writes valid defaults, updates validate their inputs
before the first storage read, and deprecation changes only the deprecation
flag. Each writes the payload before publishing the same fields.
The linked model instantiates these effects with the persistent `Spoke(id)`
key, the shared TTL policy, the `LastSpokeId` instance counter, and the
`config/spoke` event. A successful write stores a canonical payload and
publishes the same fields. The planner decodes that payload before renewing
TTL and derives numeric curve validity from the stored-spoke invariant.
Every sequence of modeled admin transactions starting with valid stored
curves preserves the invariant. A failed operation retains its input ledger
and events. The native governance test also checks the persistent key, raw
payload and emitted event.

The lifecycle proof starts from a fresh Controller with no persistent
rows and applies its constructor's instance writes. Modeled sequences
of spoke configuration, version migrations, and upgrade scheduling
preserve valid curves through successful commits and rollback. The current
migration only writes the app version. Upgrade scheduling can write the
pause flag and replace executable metadata. Its failure rolls back the
pause and its event. Native Controller tests check the migration result,
the unchanged spoke payload, and the failed upgrade rollback.

The planner carries the invariant from its starting ledger through
listing checks, the linked Reflector aggregator, and the Pool index
read. The same proof shows that a successful plan leaves valid curves
for the next operation. Delegated provider and fallback calls must
preserve the Controller's spoke values. Executing replacement code and
other intervening transactions still needs preservation proofs. The
typed public admin model reads the stored owner, authorizes against the
operation's invocation arguments, then renews instance and code TTL
before the body. With the shared classic-account authorization model,
the spoke invariant survives arbitrary modeled admin transactions.
The SDK boundary converts the flat arguments in declaration order before
owner lookup and authorization. The upgrade decoder requires a 32-byte
hash. The add return encodes the ID of the actual stored configuration.
Errors at decoding, authorization, renewal or the body preserve the
transaction savepoint. This wrapper models the supported admin exports.
General Host dispatch correspondence and metering remain open, as do
valuation, debt and repayment bounds from reachable states.

`live_liquidation_seize_all_witness` extracts the unhealthy snapshot and
configured curve from the linked planner. For a nonempty seize-all plan
in the seizure calculation domain, it identifies the repayment carried
into settlement with the exact normalization result and derives the
ordered seizure rows in the same cache as settlement. With the numeric
repayment and estimate bounds it derives `NormSpec` and the full repayment
check for the actual merged payment rows, with normalization, seizure
calculation and settlement all using the snapshot cache. The same witness
supplies the collateral row valuation domain from the successful market
lookups and the numeric row bounds. Both funded theorems derive the planned
USD sum's i128 bound from the normalized plan's checked total. The successful
seize-all flag establishes insolvency, so this path has no whole-unit
raise premise. If the seizure
list is empty, the extracted planner refunds every normalized token
amount, including legs worth zero in USD, and clears all repayment legs.
Both modeled settlement modes then report `InvalidPayments` before
calling the Pool to repay.

The extracted normalization now proves that it preserves the planning
cache. It derives `repays_all_debt` from the full-close quote, matching
repayment and debt counts, and each repayment's ceiling-rounded token
balance in that cache.

## Proved from extracted Rust

The vertical ties successful source executions to the following properties:

* the repayment estimate is nonnegative and no greater than total debt;
* the bonus is nonnegative and no greater than the computed maximum;
* the estimate leaves no sub-five-WAD debt tail outside the explicit
  insolvent/HF-preserving-cap case;
* a liquidatable solvent estimate uses an HF-preserving seizure rate or closes
  the debt completely with zero bonus;
* a built plan seizes each supplied asset at most once, by a strictly positive
  amount no greater than the account's held shares;
* both `offered = none` and `offered = some ...` repayment paths build Pool
  actions from the actual receipt chosen by the extracted model, credit no
  more USD than planned, and either preserve seizures or floor every seizure
  by the received/planned ratio;
* the gross share value of the permitted `seize_all` legs is bounded by
  the bonus-adjusted planned repayment plus
  the capped quote and valuation rounding allowances, multiplied by the
  measured-to-planned repayment ratio. The ratio is one for full credit and
  zero for zero credit. `liquidation_measured_seize_all_share_value_bound`
  uses the same prices and supply indexes for the snapshot and share valuation.
  Its receipt-adjustment premise comes from the full or short credit cases of
  `liquidation_measured_seize_all_vertical_spec`;
* Credit-mode success on a nonempty seizure list requires the receiver and
  liquidated account to share a spoke;
* after the earlier freeze and share-split checks succeed, a wrong-spoke
  receiver produces the exact next Aeneas assertion failure;
* the Credit fee is the exact ceiling of the scaled bonus-share fee and fee
  plus receiver credit equals the permitted scaled seizure exactly;
* bad-debt handling has exactly the empty-debt, socializable-debt and no-op
  branches exposed by the extracted function;
* the division-free HF-preserving-rate inequality is exposed directly; the
  imported `health_after_hf_preserving`, `health_after_target` and
  `health_after_executed_plan` theorem types supply the full post-state and
  normalized-production-plan branches under their premises. For the unscaled
  `seize_all` update, `health_after_seize_all` computes health from the supplied
  post-state debt and the weighted collateral of skipped legs. If every leg
  emits and debt remains, health is zero. In Credit mode,
  `liquidation_credit_seize_all_health` derives the surviving supply rows
  from the ordered plan and full- or short-receipt adjustment when the
  extracted Controller Credit application succeeds. It values these rows
  and the post-repayment debt in the context returned by that application.
  It proves zero credit leaves weighted collateral unchanged at those
  prices and indexes. The original supply rows must have unique keys and
  positive balances. Removing zero rows after a debit preserves valuation.
  `update_or_remove_supply_position_exact` proves that the extracted
  Controller update removes a zero position or writes the encoded row in the
  SDK map model. `applied_share_credit_debits` derives the whole borrower
  account from an ordered fold of the permitted entries when the extracted
  Credit loop succeeds. `creditShareDebit_raw_row` proves that each admitted
  debit subtracts exactly the permitted shares and preserves the risk stamps
  on a surviving row. `applied_share_credit_account_frame` keeps the borrow
  map from the repayment stage. `apply_repay_batch_results_eq` derives
  that borrow map through an ordered merge of the Pool response vector.
  It rejects a length mismatch before entering the merge.
  `repay_merge_result_eq` uses each returned scaled debt and market index,
  runs the spoke exit check before writing either, and drops debt rows at
  zero via `update_or_remove_debt_position_eq`.
  [The linked Repay bridge](../integration/ControllerRepayHost.lean) supplies
  the response vector from the modeled Soroban Pool invocation, decodes its
  exact mutations, and runs the extracted Controller merge. Its funded
  liquidation entry measures each token receipt for both the Pool action
  and the extracted Controller USD credit.
  [The Credit calculation bridge](../integration/ControllerLiquidationHost.lean)
  proves both the `seize_all` value bound and post-execution health in
  `funded_credit_seize_all_health`. The two conclusions use the same
  measured credit and permitted seizures. Zero measured credit forces
  every permitted gross and bonus share amount, native asset amount, and
  native protocol fee to be zero. The value bound uses the
  normalized plan's snapshot prices and indexes. The risk check values
  the remaining collateral and merged debt with its returned context.
  The theorem requires the normalized plan, successful linked execution,
  and the stated valuation premises. Its health result is the value at
  the risk check, before any later bad-debt cleanup. The linked Pool fee-seizure child
  receives the exact positive fee vector from the extracted Credit loop.
  It adds the fees to accrued protocol revenue, commits the market rows,
  and publishes the ordered snapshots before the risk check. The
  Controller writeback records the summary event from measured credit
  and the planned bonus. It persists both borrower maps and the
  receiver's supply map and renews existing account keys.
  `ordered_credit_carries_usage_into_writeback` derives the borrower
  spoke's buffer from the ordered Pool repayment results before
  receiver checks. Each repayment consumes its exact debt-share debit.
  Only the fee shares consume supply usage. A zero debit skips the read
  and a missing usage row stays missing. The borrower and receiver
  finalizers persist the same buffer before their respective account maps.
  They renew nonempty rows and delete rows whose counters both reach zero.
  Repeating the persist leaves the usage values unchanged. The shared
  row theorem also proves the same deadline after a repeat write at the
  same ledger time when intervening writes leave that slot untouched. An error in
  either modeled persist rolls back linked repayment, fee settlement,
  events and writes. After each successful extracted Credit leg, the
  linked model debits its positive fee from live supply usage before
  advancing to the next leg or invoking Pool to seize the fees. The
  finalizers persist that same usage buffer. The separate receiver
  finalizer extracts the production `LiqCredit` delta calculation. It
  skips zero net shares before reading the receiver row and encodes the
  final balance and risk parameters, the seizure index, and the token
  amount computed by half-up RAY multiplication followed by asset-unit
  flooring. It publishes only a nonempty batch and pairs it with the
  receiver's usage and supply writes. The linked finalizer derives the
  borrower batch from the gross post-debit rows of the extracted Credit
  loop and from the actual Pool repayment mutations. The proof orders the
  summary, borrower batch and receiver batch, omitting empty batches.
  The receiver batch uses Normal mode, which production requires for
  existing receivers and assigns to fresh receivers.
* `planExistingCredit` links the typed existing-receiver call to extracted
  planning. It checks liquidator authorization and the flash-loan flag,
  loads the borrower before checking empty payments, and loads the receiver
  through the shared ledger and Position NFT code. It proves the order of
  the receiver's distinct-account, lookup, spoke, Normal-mode and
  owner-or-active-delegate gates. The borrower mode and both position
  maps come from the loaded accounts. The planner consumes the authorized
  request payments and the decoded borrower, and full-close offers come
  from aggregating those same payments. `executeExistingCreditBeforeCleanup`
  uses a supplied context and runs the linked
  repayment, scales seizures to the measured credit, and checks the
  receiver before Credit writes or fee settlement. The guard counts
  deduplicated new positions with positive net shares. It allows top-ups
  after a limit reduction and reads live decimals for whole-unit isolation.
  A receiver-limit failure rolls back admission and repayment.
* `executeFreshCreditBeforeCleanup` implements the typed `Credit(0)`
  path. It shares the borrower authorization and account load with
  existing Credit, then mints a Position NFT to the liquidator and
  initializes empty Normal-mode metadata in the borrower's spoke.
  The unwind can mint in a deprecated spoke. The fresh receiver
  skips the governed position count and still runs whole-unit isolation
  after repayment scales the seizure. The same minted token id is used
  for receiver finalization and returned by the model. A planning or
  settlement failure restores the ledger from before the mint.
* `executeExistingCreditWithLiveMarkets` and
  `executeFreshCreditWithLiveMarkets` derive the borrower's planning
  prices and simulated indexes through the shared loader, starting with
  an empty cache. It calls the configured Price Aggregator through the
  linked oracle callback and reads the configured Pool through bulk
  index simulation. Lean proves that the decoded cache covers every
  portfolio key, so the extracted portfolio loader retains those values.
  The model reads the repayment pause flag before loading markets.
  After the extracted risk snapshot and before curve calculation, it
  reads and renews the borrower's stored spoke configuration. The
  extracted planner builds the liquidation curve from that decoded row
  and uses it to normalize repayment. The modeled seizure-flag replay
  runs before funding offers are selected. Exact production error
  priority, remaining opaque planning dependencies, signed authorization,
  SDK wire decoding and metering remain open.
* `finishCreditCleanup` models the stage after Credit finalization. It
  uses the extracted insolvency and USD 5 collateral gate, sends every
  remaining deposit and debt to the owner-authorized Pool seizure
  batch, persists spoke exits, and emits `CleanBadDebtEvent` before
  deleting the Controller's four borrower rows and issuing the
  configured Position NFT burn call.
  `staged_bad_debt_cleanup_reconciles` connects the Controller's remaining
  positions to the authorized Pool batch. Every leg commits its exact
  extracted cache before the next leg reads the ledger, including when
  the two sides share a market. The deposit leg reclassifies the exact
  supply shares as revenue. The borrow leg burns the exact debt shares
  and writes down the accrued supply index within its floor. Cash is
  unchanged by accrual and seizure. Tracked Pool invariants survive the
  entire batch and the Controller's spoke-usage writeback, assuming valid
  entry markets, canonical address encoding, and separate storage namespaces.
  `finish_socialized_liquidation_reconciles` carries the same accounting
  trace and tracked invariants through the final Controller deletions and
  NFT burn. Those two operations preserve the committed Pool accounting
  rows. The final events append `CleanBadDebtEvent` and the former owner's
  NFT burn in that order after the Pool's snapshots.
  `executeExistingCredit` and `executeFreshCredit` pass the exact
  in-memory buffer from finalization into cleanup. The composed
  rollback restores the ledger from before admission if cleanup fails,
  including the fresh receiver mint when present. Both typed callers run
  the configured linked Position NFT burn. The model executes the
  Controller authorization, instance and code TTL renewal, ownership
  update and both enumeration updates. It proves that the same token
  identifying the removed borrower loses its owner, approval and reverse
  indexes, the owner balance and total supply each decrease by one, and
  the burn event names the owner read by the NFT.
  `liquidation_cleanup_borrower_state` applies to both Transfer and Credit.
  When neither removal condition holds, cleanup returns the finalized
  ledger exactly. Empty accounts and accounts whose residual debt is
  socialized lose all four Controller rows and NFT ownership. With a
  readable metadata footprint, a subsequent full account load reports
  `AccountNotFound` before any NFT call. This proof assumes the Controller
  and registered NFT use separate storage namespaces. A failed NFT child
  propagates its trap and restores the ledger. Production Host
  correspondence, including metering and wire decoding, remains open.

The common repayment and scaling precede the liquidation-mode dispatch.
`executeFundedAssetSeizure` links the asset-transfer branch through the Pool
payout. It runs the extracted Controller loop on seizure entries adjusted
to the measured repayment, encodes the resulting withdrawal batch, and
executes the owner-authorized Pool call. `funded_transfer_seize_all_health`
uses the same measured-credit bound as Credit. It proves that the Pool
requests preserve the adjusted legs' asset, native amount, and protocol
fee in order. With zero measured credit those requested amounts and fees
are zero. A zero-amount withdrawal can still close shares whose native
value rounds to zero. Health uses the Controller rows merged from the
Pool mutations and is computed before cleanup. The theorem assumes the normalized plan
and valuation domains. Its value ceiling applies to the permitted gross
shares at snapshot prices and indexes. The Pool bridge rebuilds market
inputs from ledger rows, runs extracted withdrawal accounting, writes the
resulting market state, and uses the exact net amount for its SAC transfer.
The gross mutations go back to the Controller in batch order.
`asset_seizure_child_payment_bounds` matches each decoded request to
that same scan's successful payout and returned gross mutation. It proves
that net plus fee equals gross and that gross is at most the requested
native amount. The combined Transfer theorem values those net payments
using the prices and decimals of the corresponding receipt-adjusted
seizures. Its USD ceiling is the measured-repayment share-value ceiling
plus an explicit allowance for the two half-up conversions on full
receipts. Short receipts floor both conversions and add zero allowance
at this step. This proof assumes address encoding round trips and the
tracked Pool market invariants at entry to the withdrawal child. The proof
reuses the source supplier-backing bound, preserves the stored market
invariants through batch execution and token calls, and establishes that
a late Pool payout failure restores the modeled ledger from before
repayment. A zero-close attempt catches recoverable token errors and
propagates nonrecoverable failures in the modeled Host.

The Controller now extracts the production helpers on each side of the
withdrawal usage exit. The linked merge pairs the requests with the gross
Pool mutations in order, sets the returned index, debits the exact scaled
share decrease, preserves the risk stamps, and encodes the resulting row
and gross event amount. `finalized_asset_transfer_ledger_exact` proves
the borrower supply and debt row values and the retained usage writes.
The finalizer emits the liquidation summary followed by the optional
borrower batch. `executeAssetTransferAndCleanup` passes the merged
borrower, recalculated totals and the retained usage buffer to the same
cleanup used by Credit. Success returns zero. Failure during finalization
or cleanup restores the modeled ledger from before repayment.

`invokeSdkTransferLiquidation` opens the four outer SDK arguments and
authorizes the `Transfer` invocation with the original payment vector.
It checks the flash-loan flag, loads the borrower and Position NFT owner,
and rejects an empty payment list before reading payment rows. Planning
decodes one row and checks its repayment listing before decoding the next
row or valuing the portfolio. A rejected earlier listing therefore takes
precedence over a malformed later row. The linked portfolio and spoke
reads supply the extracted plan. Planning checks the original seizure
list, and an empty normalized repayment batch fails before funding.
Funding repeats the listing guard on each planned repayment leg. After
Pool repayment, the Controller checks each debt usage exit before
updating that leg's index and debt row. Its retained buffer flows through
withdrawal into the final writes. A rejected exit restores staged Pool
effects before any collateral payout. Seizure application checks the
receipt-adjusted list again. The return is inline SDK zero. The signed variant
uses the Host model's classic signature and nonce handler at the root
and during token funding. Any error restores the original modeled ledger,
including the authorization state.

`invokeSdkLiquidation` dispatches both modes from the same outer SDK
decoder. Credit authorizes the original payment vector and mode payload,
then admits the receiver before the lazy payment scan. It reuses the
same-spoke and owner-or-delegate checks for an existing receiver and the
linked NFT mint for `Credit(0)`. It checks receiver limits and the
receipt-adjusted seizure listings before applying Credit. The returned
words encode the requested existing ID or the freshly minted ID.
If return encoding fails, rollback restores the ledger from before the
SDK call, including any fresh mint.

Transfer batches its receipt-adjusted seizure listing reads. Credit
checks each adjusted listing during the fee scan. The extracted Credit
body still carries an abstract usage guard, and the linked model
checks the concrete usage debit after the extracted body returns.
General native signed correspondence and exact production ordering
and metering remain open.

## Explicit source assumptions

The extracted model represents external calls and Host-backed helpers as
opaque functions. The measured receipt is an explicit `pull` function subject
to `ApplyLegWithPullOK`; this theorem does not establish a real SAC balance
delta. Plan and health theorems require their documented map-distinctness,
value-domain, representability and post-state relation premises. Oracle prices
and indexes are consumed as context inputs; this module does not establish
their provenance or freshness.

## Remaining public-execution obligations

A complete public liquidation proof must connect the extracted contract
functions to the SDK and Host semantics in Soroban Lean and establish:

1. public decoding, liquidator authorization, owner/receiver rules and the
   exact authorization tree;
2. oracle and market-index calls, price acceptance, risk totals, plan
   construction and exact first-error order;
3. real token balance deltas for every repayment and Pool action;
4. exact contract error translation across both modes;
5. Controller, Pool and Position NFT writes, spoke usage, ownership and frames;
6. events and their order;
7. bad-debt cleanup, full account removal and NFT burn when reachable;
8. exact contract errors, traps and Host resource failures;
9. atomic outer rollback after every late child-call, storage, token or event
   failure;
10. correspondence between the pinned production execution and the linked
    Lean model, including metering. Native replay is evidence for individual
    executions.

Until those obligations are composed through linked Soroban Lean execution,
this module has zero endpoint and zero production-verification credit.
