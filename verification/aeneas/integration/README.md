# Pool and Soroban host arithmetic

[PoolHostI256.lean](PoolHostI256.lean) relates the Pool Aeneas model of checked
signed addition, subtraction, multiplication, division, and Euclidean remainder
to Soroban Lean's host arithmetic model. Decoding a successful host result
gives the exact Pool result. The bridge maps host arithmetic-domain errors
to the Pool model's overflow or division-by-zero errors. The theorems start
with typed operands at the arithmetic layer.

## Replay

Set `SOROBAN_LEAN_ROOT` to the absolute path of the pinned Soroban Lean
checkout. The bridge passes the axiom audit at Soroban Lean commit
[`c23a7ef`](https://github.com/mihaieremia/soroban-lean/commit/c23a7ef61aa2d3c6572cc49f6f08b4645fbdd640).
From the root of the lending checkout, run:

```sh
(cd "$SOROBAN_LEAN_ROOT" && lake build SorobanLean.Host.Math)
cd verification/aeneas/lean
lake exe cache get
lake build Audit PoolAeneas.FunsExternal

audit_dir=$(mktemp -d)
lake env sh -c '
  export LEAN_PATH="$LEAN_PATH:$1:$2"
  lean -DwarningAsError=true -R ../integration -o "$2/PoolHostI256.olean" ../integration/PoolHostI256.lean &&
  lean -DwarningAsError=true --stdin
' sh "$SOROBAN_LEAN_ROOT/.lake/build/lib/lean" "$audit_dir" <<'LEAN'
import Audit
import PoolHostI256
#assert_standard_axioms PoolHostI256
LEAN
```

With the imports already built, start at the temporary audit directory from
`verification/aeneas/lean`. Both projects select their Lean version through
their existing `lean-toolchain` files.

## Pool Supply transaction model

[PoolSupplyHost.lean](PoolSupplyHost.lean) connects the extracted Supply batch
to the typed Soroban Lean storage, event, authorization and transaction models.
It checks the vector argument and the canonical entry maps, loads the Pool's
instance `Owner`, and uses the shared `require_auth` model. Successful
accounting witnesses are translated into writes at persistent
`State(HubAssetKey)` slots and the ordered `market / batch_state_update`
payload. The proofs cover unrelated storage slots, visible writes, and
rollback on argument, authorization or accounting failure.

The Pool leg exposes its pre-commit cache through an extracted production
helper. The linked scan obtains each write payload from that cache,
including the stored accrual timestamp, and projects the same execution
to the extracted mutation and event snapshot. The invocation takes no
list of caller-supplied write caches.

The SDK `Owner` read checks presence, reads the value if present, and
converts it to an address before calling `require_auth`. A missing owner
returns contract error 2100. A malformed owner traps during conversion.
The source-account and non-invoker paths return `Auth/InvalidAction` on a
denied grant. The native regression checks all three failures and compares
ledger rows, TTLs and committed market events before and after rejection.

The public metered model can decode the Pool contract-instance row from the
admitted ledger and use its storage map to charge Owner key construction,
instance initialization, presence and value lookup in the Supply child frame.
The storage imports charge dispatch and key integrity, and a returned object
charges integrity and relative-table allocation before SDK conversion.
The generic search proof
used for Controller Pause also shows that a successful Owner lookup selects
the value from that map. Agreement with the typed gate requires the live slot
to agree with the admitted instance and the conversion and comparison callbacks
to implement their stated semantics. A lookup failure skips authorization,
instance renewal and accounting. The public rollback theorem restores the
invocation savepoint and retains the reached meter. The optimized Pool fixture
records 41 normal Host charges through the returned Owner. In the linked
Controller case, `require_auth` adds 11 charges through the immediate invoker
comparison. The model derives the argument copy sizes from the child frame.
A rejected charge stops before the typed authorization result, before instance
renewal and before accounting. The model assumes valid frame memory and distinct
address handles for this comparison. Authorization paths beyond the immediate
invoker comparison, guest instruction fuel, and custom-account callback
correspondence remain separate obligations.

`scan_matches_generated_return` relates the scan directly to the generated
batch return. Given matching decoded SDK inputs and the synchronized market
invariant, it derives the ordered leg witnesses, write caches, and returned
mutation list from that return.

The public Controller Supply success theorem also derives the ordered Pool
effects trace from the same ledger scan. After instance and code renewal,
replaying the typed trace reconstructs the exact Pool store and event
buffer returned to the Controller. Each leg retains its decoded market
key for renewal and its Aeneas cache for the state write.

The source bridge derives the extracted read environment from the same
modeled live ledger and clock used by the Host invocation. It reads
`Params(HubAssetKey)` and `State(HubAssetKey)` through enforcing storage,
decodes their fields, and composes the generated cache load with the
existing accrual proof. The pre-accrual market invariant and validated rate
model remain explicit premises.

The linked Pool entry renews instance and code TTL before scanning the SDK
vector. Each leg decodes its entry, checks the signs, reads Params and State,
renews both market TTLs, checks the clock, runs the extracted leg, and stages
the persistent write before checking for a repeated market. The next leg
reads that staged store. The exact-write theorem ties the stored payload to
the extracted cache, and the per-leg accounting theorem applies the existing
Supply accounting specification to the live input state. The outer savepoint
covers instance, code and market TTLs, staged writes, and event publication
if a later leg or return encoding fails.

The native repeated-market regression covers a second leg that exceeds the
market ceiling after seeing the first leg's write. The ceiling rejection
occurs before the duplicate-market guard, and the transaction restores the
original market state and event log. The staged model also classifies reached
insolvency and zero-mint guards using their contract error codes.

The metered effect trace checks instance and code renewal with
`ContractTtl.extendBoth`, including reference storage projection. It uses
the enforcing persistent TTL operations for Params and State and
`Budget.bulkCharge` for charge checkpoints. The rollback theorem works at
any checkpoint in the supplied trace and retains the failed operation's
meter. The native TTL regression ages the entries, rejects a duplicate
after processing a leg, and checks that the original instance and market
TTLs, market state, and committed event log survive.

The signed owner model uses the shared authorization manager, including
the classic-account verifier and a callback for custom accounts. Its
savepoint restores nonce writes, authorization trackers and callback
effects if Supply fails after authorization. Metering inside the signer
callback is outside this projection.

The general trace still takes its charge schedule and checkpoints as
inputs. Production correspondence needs to show that native execution of
arbitrary Supply inputs produces those checkpoints, including auxiliary
accrual events and the contract errors erased by extraction.

The bridge was checked with Soroban Lean revision
`5bd516b0c7ab61b80d2c5203ef3486d066df5b41`. From the lending root:

```sh
(cd "$SOROBAN_LEAN_ROOT" && lake build SorobanLean.Host.GuestLedger SorobanLean.Host.BudgetDispatch)
cd verification/aeneas/lean
lake build Audit PoolAeneas.Proofs.SupplyBatch SourceBranches.PoolRepayRefund

audit_dir=$(mktemp -d)
lake env sh -c '
  export LEAN_PATH="$LEAN_PATH:$1:$2"
  lean -DwarningAsError=true -R ../integration -o "$2/PoolSupplyHost.olean" ../integration/PoolSupplyHost.lean &&
  lean -DwarningAsError=true --stdin
' sh "$SOROBAN_LEAN_ROOT/.lake/build/lib/lean" "$audit_dir" <<'LEAN'
import Audit
import PoolSupplyHost
#assert_standard_axioms PoolSupplyHost
LEAN
```

### Linked Controller and Pool Repay

`ControllerPublicRepay.public_repay_settlement_or_rollback` checks the
ordinary public flow. It authenticates the payer, aggregates payments before
loading the borrower's metadata, NFT owner and debt, and measures each payment
at the Pool after the listing and held-debt checks. It feeds those same
receipts into the Pool child. The extracted accounting separates each
receipt into booked cash and the refund to the payer. Each settled leg
retains the input ledger and the exact generated accounting result.
The full generated `ops.repay.apply` runs in one source environment with
inputs from the entry ledger. The proof shows that installing the token
callback leaves generated accounting unchanged, including any number of
accrual chunks. The callback projects the modeled SEP-41 call on the
staged ledger, with the market token, Pool sender, payer and exact excess.
A zero excess skips the call. A refund error projects to a source abort.
The rollback theorem carries the ledger and duplicate-market history
through any successful prefix. A later refund rejection wins over
remaining SDK action decoding, keeps the exact modeled error across the
Pool child boundary, and restores the public entry savepoint.
The bridge derives the staged frame from the same ledger and accounting
execution. The Controller applies the returned mutations in order,
publishes the debt and usage
writes and repayment event, or restores the entry state. The proof uses
initialized market accounting, canonical asset IDs and a storage-preserving
authorization callback. The typed merge decodes the whole debt map before
applying the returned mutations. Exact production error ordering for
malformed unvisited debt rows and general Host correspondence remain open.

[ControllerRepayHost.lean](ControllerRepayHost.lean) encodes the
Controller's prefunded actions and opens the Pool child frame. The Pool
reads and authorizes its stored owner, runs the ledger scan, and publishes
the mutations it produced. The Controller decodes the return, checks its
arity, and applies the extracted repayment merge in request order. The
bridge derives the result length from the scan and proves that a late
Controller merge failure restores the original ledger. The input action
codec assumes the same address-to-handle mapping on both sides.

For liquidation, `invokeFundedLiquidationRepay` selects the planned pull
or full-close offer, measures the Pool balance before and after the token
transfer, and sends that delta with the existing debt shares. The same
receipt drives the extracted Controller's capped or floor-rounded USD
credit. A failure during funding or settlement restores the ledger from
before the first transfer. The bridge returns the Controller account and
index cache for subsequent settlement. It retains the ordered request and
mutation pairs so the Credit finalizer can derive the Controller usage debits.

For an admitted Credit-mode `seize_all` plan,
[ControllerLiquidationHost.lean](ControllerLiquidationHost.lean) connects
the funded repayment to extracted seizure scaling and risk calculation.
The funding credit drives the seizure ratio, the repayment merge supplies
the post-repayment debt map, and the original collateral rows are carried
through repayment unchanged. The health proof uses the prices and indexes
available to the risk check.
The extracted Credit loop supplies the exact positive fee entries to
the linked Pool child before the risk check. The deposit-side Pool path
reclassifies those shares as revenue without changing cash or total
supply after accrual, persists the market row, and publishes the
ordered snapshots. The modeled Controller summary event reports the
measured credit and the planned bonus after the fee child, before the
risk check. The position writeback builds SDK-ordered maps from the
calculated accounts, writes both borrower maps and only the receiver's
supply map, deletes empty maps, and renews existing user keys. Credit
checks each debt usage exit during the ordered repayment merge, before
receiver checks and share settlement. Writeback adds the positive fee
debits to the retained repayment buffer. Both finalizers persist that
buffer before writing their account maps, renewing nonempty usage rows
and deleting empty ones. A write failure rolls back the full modeled
transaction.
`finalizeFundedCredit` derives the borrower batch from the Pool's actual
repayment mutations and the extracted Controller's gross seizure rows.
It publishes that batch after the summary and before the receiver's net
credit batch. Only nonempty batches are published. `planExistingCredit`
ties existing-receiver admission and extracted planning to the typed
request, live account rows, and Position NFT ownership. It shares the
active-manager and current-owner delegate-grant check with Supply. The
planner still takes market and spoke context as an input.
`executeExistingCreditBeforeCleanup` composes planning with the funded
finalizer. Its receiver guard runs after repayment scaling and before the
fee child. It counts only new markets with positive net shares, reads the
governed limit, and checks whole-unit isolation using live Pool decimals.
A guard failure rolls back the ledger from before admission.
`executeFreshCreditBeforeCleanup` uses the same planning and settlement
with a new Normal-mode Position NFT account in the borrower's spoke.
It allows deprecated spokes, returns the minted token id, and restores
the mint on later failure. The two `WithLiveMarkets` execution functions
derive the planning portfolio's prices and simulated indexes through
the configured contracts. Their cache coverage proof ensures the
extracted portfolio loader retains the linked values. The oracle call is
a linked callback. The planner also decodes the live spoke row after
the risk snapshot and passes it into extracted curve and repayment
calculation. The modeled spoke admin transactions preserve the validity
of stored curves through successful writes and rollback. From the
planning-entry invariant, listing and index reads and the modeled Reflector
aggregator preserve spoke values. The shared aggregator proof also covers
Supply's Pool accounting rows. Providers and fallback handlers must
preserve the relevant rows across their delegated price calls.
Exact per-leg error order, metering, and general native Host
correspondence remain proof obligations.

The `finishCreditCleanup` stage uses the extracted bad-debt
gate. The linked Pool applies deposit reclassification and borrow
socialization through the same owner-authorized batch. The Controller
persists usage, emits the event, and removes the account rows before
the configured NFT burn. Both typed Credit executions carry the
finalizer's retained usage buffer into this stage. Their transaction
theorems restore the entry ledger on failure. The typed calls resolve the
configured Position NFT and execute its burn model. The NFT authorizes
the Controller, renews instance and code TTL, clears the owner and
approval, decrements balance and total supply, updates both enumerations
and emits the burn event. Lean proves the owner and approval removals,
the counter writes, the two deleted reverse indexes, and the event for
the owner loaded from storage. A failed linked burn propagates its trap
and restores the transaction entry ledger. General correspondence to the
metered production SDK and Host remains open.

For asset-transfer liquidation, `executeFundedAssetSeizure` feeds the
measured repayment into extracted seizure scaling and uses the extracted
Controller loop to build the Pool withdrawal entries. The linked Pool
checks owner authorization, reads the market from the ledger, commits
extracted accounting, and pays the liquidator the net amount after fees
through the SAC model. The shared mutation decoder returns the gross
amount, updated position, and index for each leg. A late payout failure
rolls back the modeled repayment and withdrawals. The Controller merge
reuses the extracted production withdrawal helpers. It applies the
ordered results to the borrower, checks the exact supply usage exit,
persists the borrower maps and usage, and emits the gross deltas after
the liquidation summary. The composed Transfer settlement passes that
same borrower and usage buffer into the shared bad-debt cleanup and
returns zero. Late finalization or cleanup failure restores the ledger
from before repayment. `invokeSdkTransferLiquidation` opens the outer
SDK arguments, authorizes the `Transfer` invocation with the raw payment
vector, and loads the borrower. It decodes each payment and checks its
listing before reading the next row. The linked plan uses the live
markets and spoke and checks the original seizure list before funding.
The repayment merge debits usage before updating each debt row and
index, and carries the retained buffer into finalization. Transfer
rechecks the receipt-adjusted seizures before payout. Success returns
inline zero. The signed wrapper uses the shared classic-account
authorization function. Entry failure restores the original modeled
ledger and signed nonce state. Native signed correspondence, exact
production error order, and metering remain open.

The shared `invokeSdkLiquidation` dispatches Transfer, existing Credit,
and `Credit(0)` from the decoded mode. Credit resolves the receiver
before the same lazy payment scan used by Transfer. It retains the
requested existing ID or the minted ID through settlement, then passes
that ID to SDK return encoding. A late error, including failure to
encode the return, restores the ledger from entry and discards any
fresh mint. Each Credit leg checks its adjusted listing and debits
its positive fee from live supply usage before the next leg or the
Pool fee call. Writeback persists the resulting usage buffer.

With the lending and Soroban Lean dependencies built, check the bridge
and its axiom dependencies from `verification/aeneas/lean`:

```sh
lake build SourceBranches.PoolRepayRefund
audit_dir=$(mktemp -d)
lake env sh -ec '
  export LEAN_PATH="$LEAN_PATH:$1:$2"
  lean -DwarningAsError=true -R ../integration -o "$2/PoolSupplyHost.olean" ../integration/PoolSupplyHost.lean
  lean -DwarningAsError=true -R ../integration -o "$2/ControllerSupplyHost.olean" ../integration/ControllerSupplyHost.lean
  lean -DwarningAsError=true -R ../integration -o "$2/ControllerSupplyMarkets.olean" ../integration/ControllerSupplyMarkets.lean
  lean -DwarningAsError=true -R ../integration -o "$2/ControllerSupplyCreation.olean" ../integration/ControllerSupplyCreation.lean
  lean -DwarningAsError=true -R ../integration -o "$2/ControllerRepayHost.olean" ../integration/ControllerRepayHost.lean
  lean -DwarningAsError=true -R ../integration -o "$2/SupplyPriceAggregator.olean" ../integration/SupplyPriceAggregator.lean
  lean -DwarningAsError=true -R ../integration -o "$2/ControllerLiquidationHost.olean" ../integration/ControllerLiquidationHost.lean
  lean -DwarningAsError=true --stdin
' sh "$SOROBAN_LEAN_ROOT/.lake/build/lib/lean" "$audit_dir" <<'LEAN'
import Audit
import ControllerLiquidationHost
#assert_standard_axioms PoolSupplyHost
#assert_standard_axioms ControllerSupplyHost
#assert_standard_axioms ControllerSupplyMarkets
#assert_standard_axioms ControllerSupplyCreation
#assert_standard_axioms ControllerRepayHost
#assert_standard_axioms SupplyPriceAggregator
#assert_standard_axioms ControllerLiquidationHost
LEAN
```

### Check the native Supply dispatch charge

Use the dispatch charge checker from Soroban Lean revision
[`2ab2c2a`](https://github.com/mihaieremia/soroban-lean/commit/2ab2c2a78c9dc00be500bd9d9af0abe3f8ab2f4b)
for Protocol 28, the replay's `soroban-env-host 28.0.2` release. It extracts
the pinned Rust methods, audits the Charon LLBC for the guard's writeback
and drop, and derives the dispatcher charge from the forwarding body.

```sh
python3 "$SOROBAN_LEAN_ROOT/scripts/test_native_dispatch_charge.py" --protocol 28 \
  --host /path/to/rs-soroban-env --output /tmp/lending-dispatch-charge \
  --charon "$AENEAS_HOME/charon" --aeneas "$AENEAS_HOME/aeneas" \
  --aeneas-library "$AENEAS_HOME/backends/lean"
```

After building the Pool bridge, use the same audit directory from
`verification/aeneas/lean` and add the native proof package.

```sh
lake env sh -ec '
  export LEAN_PATH="$LEAN_PATH:$1:$2:$3"
  lean -DwarningAsError=true -R ../integration -o "$2/NativeSupplyBudget.olean" \
    ../integration/NativeSupplyBudget.lean
  lean -DwarningAsError=true --stdin
' sh "$SOROBAN_LEAN_ROOT/.lake/build/lib/lean" "$audit_dir" \
  /tmp/lending-dispatch-charge/refcell/native-budget/proof/.lake/build/lib/lean <<'LEAN'
import Audit
import NativeSupplyBudget
#assert_standard_axioms NativeSupplyBudget
LEAN
```

The Supply theorem connects the extracted `Budget::bulk_charge` result
and the reviewed LLBC cell transition to a reached checkpoint. It covers
all native cost types and arbitrary charge inputs and limits. A charge
error restores the original storage, contract TTLs, and events, and
retains the charged meter. Borrow contention has the exact
`Context/InternalError` trap and preserves the meter. The lifecycle
interpretation assumes a live Rc referent, Rust projection laws for raw
pointers and UnsafeCell, and a normal return.

The dispatcher proof derives `DispatchHostFunction`, one iteration, and
absent input from the audited Rust forwarding path. It matches the exact
trap and next meter, and connects a rejection to rollback at any reached
Supply dispatch. After successful modeled protocol checks, call tracing,
and fuel settlement, a rejected dispatch charge also terminates the import
before argument decoding, invocation, or fuel refill. The Wasmi error
projection assumes the host-error box payload. Deriving every reached
dispatch and each operation's charges from native SDK and Host execution
remains open.

### Supply settlement and the Host boundary

The Aeneas CI job checks extraction drift and runs the linked Supply,
Withdraw and Repay proof gate. To run it locally, first run `verification/aeneas/run.sh`
with the pinned Aeneas tools, then run
`bash verification/aeneas/integration/check-settlement.sh` from the checkout
root. The gate builds the integration against a fresh checkout of the
pinned Soroban Lean source and audits the settlement and Supply rounding proofs
for nonstandard axioms. The Build & Test job runs the linked native
regressions against the current checkout's deploy artifacts.

The review entry point is
[`public_supply_settlement_or_rollback`](ControllerSupplySdk.lean).
For a transaction in the linked SDK model, it proves either of two outcomes.

- Success uses the token balance increase actually measured by the Controller.
  A new position NFT is minted to the payer. An existing position uses the
  live owner returned by the configured NFT contract, and a payer without
  extension rights can only top up already-held markets.
  Each extracted Pool mint accounts for that receipt in cash and for the
  same share increase in the Pool and the Controller position. The
  Controller persists its position and spoke usage, emits the corresponding
  batch event, and returns the resolved account ID. The stored market
  accounting invariant holds after commit.
- Failure restores the transaction entry state, including tentative storage,
  TTL, authorization and event changes.

The theorem begins at the modeled SDK entry with an explicit authorization
callback, linked call contracts, separate Controller, Pool and Position NFT
storage, coherent asset IDs, and initialized market accounting. The native
replay compares observable states on concrete production executions. A
general proof that the pinned SDK and Host satisfy the boundary under every
input and budget remains open.

Use the shared linked-call and transaction models to prove endpoint
accounting. Host correspondence is reusable across endpoints. The table
records the remaining Host obligations separately from the accounting claim.
The [rounding proof](../lean/PoolAeneas/Proofs/SupplyRounding.lean) uses the
receipt, minted shares, and supply index of each leg.
[`supply_batch_history_rounding`](PoolSupplyHost.lean) composes the mint
witnesses from settled batches for one market with consistent decimals.
The cumulative remainder stays below one token base unit for up to
`10^(18 - asset_decimals)` receipts, even when the supply index changes.
For a specific history, the theorem also bounds the remainder by the
sum of each leg's raw index minus one, in the same integer numerator units.
The [Pool batch accounting proof](PoolSupplyHost.lean) ties each returned
decimals value to the decoded Params row in the batch-entry ledger.
The [mixed-history accounting proof](ControllerSupplySdk.lean) preserves
those decimals for already initialized markets across modeled creation of
other markets, Supply, Borrow, Repay, Withdraw, seizure, index updates,
rate-model replacement, and failed transactions. It supports a different
transaction footprint and checked time at each step.
[`public_supply_history_rounding`](ControllerSupplySdk.lean) reads the
decimals from the initialized market at history entry and collects the
settled mint witnesses from every successful public Supply in execution
order. It applies the bound to the selected market. Rejected calls and
other endpoints contribute no mints.
At a fixed index, flooring the aggregate receipt instead of flooring each
receipt gains exactly the whole raw shares represented by the remainders.
The aggregate calculation leaves admission of an aggregate transaction open.
Three admitted floor mints in the specified synchronized caches can
accumulate more than one base unit. Reachability of those caches from
market creation is separate.

The [source-level round trip](../lean/PoolAeneas/Proofs/SupplyRounding.lean)
composes a fresh Supply with a successful normal Withdrawal from the same
market snapshot. The payout cannot exceed the credited deposit. Asking
for at least the deposit closes the position, restores the market's share
total and revenue, and returns the deposit less at most one base unit.
The [withdrawal accounting proof](../lean/PoolAeneas/Proofs/WithdrawSourceSummary.lean)
also bounds each successful full or partial payout by the value of the
shares removed from the position at that withdrawal's index.
The [owner-authorized Pool Withdraw theorem](PoolSupplyHost.lean) connects
that bound to the decoded batch, each modeled token payout, the published
market snapshots, and the encoded return. Failure restores the Pool call's
entry state.
The [SAC balance proof](PoolSupplyHost.lean) connects a positive payout to
the exact Pool token balance decrease for each distinct recipient. A
contract recipient gains the same amount, including when its prior balance
row is absent. A classic recipient gains the payout on its native account
or issued-asset trustline. An issuer redemption debits the Pool and
leaves the classic ledger unchanged. The proof equates the net payout
used by the SAC debit with the net amount booked out of Pool cash.
The [Controller merge proof](../lean/ControllerAeneas/Proofs/WithdrawSettlement.lean)
proves that the extracted merge debits the held shares by the same amount
as the spoke supply counter and removes zero positions. The
[payout reconciliation](ControllerLiquidationHost.lean) connects the
Pool's net payout bound to that same debit when the submitted position
matches the Controller's held row. The [Controller Withdraw prefix](ControllerWithdrawHost.lean)
derives the submitted rows from the live NFT-authorized account and
connects them to the normal Pool child and the returned mutation vector.
The same module reconciles the provisional mutations through the extracted
normal Withdraw merge, then stages usage and position writes, empty-account
cleanup, event publication, and return encoding. The outer transaction
restores its original savepoint on failure.
[`checked_controller_withdraw_payouts_or_rollback`](ControllerWithdrawHost.lean)
ties the decoded public return to the ordered Pool payments and the rows
read from the authorized Controller account. Each normal payout equals
its returned amount and is bounded by the value of the shares removed.
With a canonical address codec, the SDK lookup and the decoded Aeneas
account agree on the opening shares for every market. Payment aggregation
gives distinct markets, and each merge preserves the other markets'
opening rows. The Controller writes the remaining shares returned by the
Pool and applies the same share debit to any existing spoke usage row.
Portfolio restamping preserves each remaining share balance. The theorem
links the restamped account to the exact encoded position map in the
committed ledger and proves that a per-market lookup and row decode from
that value returns the Pool's remaining shares. The usage buffer determines
the final spoke usage slots. If
Withdraw closes the account, the linked NFT burn leaves those usage slots
intact and the empty position map absent. The cleanup proof uses separate
Controller and Position NFT storage namespaces.
[`checked_controller_withdraw_uses_live_solvency`](ControllerWithdrawHost.lean)
uses the shared price and index loader, extracted portfolio totals, the
live configured collateral floor, and the extracted rounding operations
for whole-unit collateral. It also links empty-account cleanup to the
configured Position NFT burn. The model now derives the per-leg refresh
decision and portfolio restamp from listing lookups and extracted risk
arithmetic. It loads only Pool indices when the first restamp changes a
row, and emits the parameter delta with that market's index. The linked
entry captures present listing rows from the admission scan. Both risk
passes reuse those bytes without refreshing TTL on a cache hit, and an
uncached lookup uses the shared persistent read and renewal. The model
does not thread newly observed cache misses through later lookups.

| Area | Remaining proof obligations |
| --- | --- |
| Authorization | Derive authorization tracker construction and matching and authentication-context construction at the reached meter. Complete native payload conversion and writer correspondence at depth and length limits and for additional credential and invocation variants. Extend cold classic-account loading to all native storage entry outcomes and reused caches. Connect metered verification and nonce consumption for newly authenticated nested credentials, including custom accounts where the protocol supports them. |
| Dispatch and cross-contract calls | Construct the Host state before argument conversion. Derive frame entry, export resolution, fuel, refunds and value translation through Controller, Position NFT, Pool, token and oracle calls. Verify provider and fallback behavior or state a contract specification for independently deployed providers. |
| Ledger and SDK reads | Derive ledger settings, admitted storage rows and lazy validation of their XDR envelopes. Carry the values and exact decode failures through all SDK reads and the return encoder. |
| Publication | Derive native finalization, the entire ledger change vector, TTL and rent metadata, and the committed event vector. Compose these with the existing rollback results, including errors during publication. |

The completion criterion is one public Supply statement over supported
invocation inputs, ledger state and budget. It should derive the measured
batch from execution and connect it to the extracted accounting, then state
the exact return, storage and TTL changes, events, and error and rollback
behavior. Native replays check each bridge on concrete executions.

- `NativeSupplyLedgerInfo` connects the extracted Protocol 28 ledger
  getters to public Supply, including the exact early error and rollback
  on persistent-minimum overflow. `NativeSupplyEnvelope` links successful
  cold Pool reads to their submitted bytes, live TTL and verified key on
  the supported decoding path.
- `SupplyHostSetup.withConvertedArguments` constructs the global argument
  words from decoded Supply values before entering the contract frame.
  The Host frame prefix, the contract frame continuation and unrepresented
  conversion arms still use effects. Charon checks the converter source
  and Aeneas translates the outer wrapper. Its current loop support
  requires a separate Lean model for recursive object conversion.
- The root can run the classic signature check at the reached budget,
  before consuming the nonce, through `sdkSupplyAuthorizeWithClassicMeter`.
  The ledger-info entry supplies the cold account load from the admitted
  footprint and XDR rows. `NativeSupplyClassic` reuses metered ledger
  search, lazy decode and key verification, then charges the account clone
  from the decoded fields. A successful load proves that the decoded ID is
  the requested signer and that the returned meter includes the clone.
  The signed Controller trace supplies the actual AccountEntry bytes for
  the signer witness and checks the clone charges.
  General native XDR correspondence, warm account reads and wrong entry
  kinds remain open. The native Ed25519 regression checks the order of
  individual verification charges.
- `MeteredAuthPayload` derives the charge order from the selected contract
  invocation tree and the credential's XDR domain. It meters Host-to-XDR
  conversion on canonical values, each serialization write, SHA-256 at the
  canonical byte length, and allocation of the digest object. Lean proves
  that any rejected write retains the reached meter and skips hashing.
  The signed Controller trace matches 107 charges in this stage on both
  success and late rejection. Native CPU cuts at the first serialization
  write and at SHA-256 return `Budget/ExceededLimit` with the original
  ledger and no committed events. Authentication-context construction
  and general native writer limits remain separate. Recapture older
  signed traces to include the new payload markers.
- The Reflector route propagates fatal Host errors from provider calls.
  `SupplyReflectorPulse` supplies resolution and base-asset spot values
  from registered Pulse instance settings. Deployment identity, ordinary
  price history, mixed providers and the fallback still require proof or
  a published provider specification.

### Check native storage reads, context-stack writeback, and map charges

Use the native storage checker from Soroban Lean revision
[`03362c8`](https://github.com/mihaieremia/soroban-lean/commit/03362c85636d91a2226aa1dedee0e76a597cd5fb).
Build `SorobanLean` in that checkout before compiling the Lending
integration. For `NativeSupplyLedgerInfo.lean`, run
`scripts/test_native_ledger_ttl.py --protocol 28` with the same Host,
Charon and Aeneas checkouts and add the resulting proof package to
`LEAN_PATH`.

```sh
python3 "$SOROBAN_LEAN_ROOT/scripts/test_native_storage_has.py" --protocol 28 \
  --host /path/to/rs-soroban-env --output /tmp/lending-storage-has \
  --charon "$AENEAS_HOME/charon" --aeneas "$AENEAS_HOME/aeneas" \
  --aeneas-library "$AENEAS_HOME/backends/lean"
```

With the same audit directory and native budget package, also add
`/tmp/lending-storage-has/proof/.lake/build/lib/lean` to `LEAN_PATH`.
Compile `NativeSupplyStorage.lean`, `NativeSupplyNonce.lean`, and
`NativePoolSupplyAccounting.lean` and `NativeControllerStorage.lean`,
then `NativeControllerSupply.lean` after `ControllerSupplySdk.lean`. Compile `NativeSupplyNonceRuntime.lean`
against the same admission package and nonce projection. Audit their
declarations as for `NativeSupplyBudget.lean`. Run
`../integration/checks/NativePoolSupplyAccountingCheck.lean` and
`../integration/checks/NativeSupplyNonceRuntimeCheck.lean` in that Lean
environment to check the joined dispatch and accounting model and the
native nonce charge cutoffs.

The generated isolation plan has no duplicate market keys after payment
normalization and canonical address decoding. A freshly opened Controller
context therefore makes its first sync request for each selected market.
The address decoder's canonicality is a premise. The scan derives
round trips for held markets from the decoded account and for requested
markets from successful SDK payment decoding and source normalization.
Successful modeled account opening also supplies the ledger map order.
The metered isolation replay obtains decimals from each reached Pool load
and proves they agree with the decoded ledger parameters. Given a matching
Controller read adapter, the replay proves the generated isolation guard
also succeeds. It identifies the ledger state entering pricing and the
cache and meter retained for funding in the modeled execution.

If a reached metered load and both of its TTL renewals succeed and the
returned decimals are below the isolation threshold, the public metered
model returns error 109 before pricing or funding. The shared prefix
replay uses the actual reached cache and Pool load to derive the
generated guard's assertion failure under the sync-read correspondence.
The SDK transaction restores the entry state, including any staged NFT
mint and caller nonce, and retains the reached meter. The compiled
regression checks exact ledger restoration, no committed events, and the
first NFT account ID on a retry from the restored snapshot.

For a projected enforcing-mode slot, the native import returns the same
presence bit as the typed ledger, or the exact footprint rejection. The
extracted instance `get` arm uses the projected warm lookup to return
the selected Host Val, the exact lookup error, or `Storage/MissingValue`.
The Lending bridge relates a failed second lookup to the SDK error and
the meter reached after successful presence. For a cold frame the
extracted presence callback produces the initialized cache, and the
extracted value callback consumes that frame with its lookup projected
at the reached meter. The value callback skips initialization and carries
the frame fields and the cache's modified bit through the read.
The extracted context-stack accessor and its effect model derive the
presence return from the projected RefCell. The callback replaces only
the top frame and returns the borrow count to zero, including when the
callback returns a lookup error. The cold `has`-then-`get` theorem uses
the stack returned by presence as the input to the value read, with only
the projected receipt refreshed at the reached meter. Every second
lookup result preserves the lower frames and releases the borrow.
The SDK result decodes the native return word at that meter, assuming
the projection preserves Bool tags. This covers `true`, `false`,
malformed values, missing values, and lookup errors. A decoded
`true` returns the public `Paused` error before authorization. The
public Supply savepoint restores the entry ledger on that rejection
or a read failure after key construction. The native Host field
projection and effects of nested borrows remain premises.

The enforcing pause fixture records both instance Host calls around their
actual map lookup. The replay checks reuse of the absolute vector handle,
the cold-to-warm cache transition, the collection and scan charges, and
matching search, comparison and hit charges. It decodes the observed return
word and checks the public `Paused` rejection before authorization, zero
committed ledger and event changes, and VM memory refund accounting.

```sh
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --linked-controller-wasm-dir /path/to/release-wasm \
  --linked-pause --output /tmp/native-linked-controller-pause.trace
```

Run `NativeSupplyReplay.lean` in the same Lean environment used for the
other native trace checks. To replay a CPU failure at every metered
checkpoint of the observed warm lookup, record the same fixture with
the baseline trace:

```sh
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --linked-controller-wasm-dir /path/to/release-wasm \
  --linked-pause --linked-pause-baseline /tmp/native-linked-controller-pause.trace \
  --output /tmp/native-linked-controller-pause-cuts.trace
```

Each cut uses a fresh enforcing Host. Its CPU limit is one unit below
the baseline counter after the selected charge. The replay checks the
successful lookup prefix, the exact `Budget/ExceededLimit` return, zero
committed effects, and import fuel and VM refund accounting for every
cut. The limits are derived from this fixture's trace.

The protocol pin gives one `MemAlloc` iteration with a 152-byte input for
allocating the durable key. The linked budget proof establishes the
native charge result and guard writeback. A failure at that reached
checkpoint stops before footprint or entry lookup, restores the Supply
savepoint, and retains the native post-charge meter.

For the footprint and ledger tables, the audited LLBC fixes the declared
entry sizes at 25 and 68 bytes. The Lean model computes the pre-search
`MemCpy` input from the live array length, then charges one entry copy on
a hit. A footprint miss or error skips the ledger lookup. A failed
pre-search footprint charge returns the native trap and rolls the Supply
savepoint back with the charged meter. The audited binary search derives
its probe indices from the live key arrays. It passes the meter between
comparisons and returns the first comparison error before any later probe
or hit charge. A footprint comparison error also skips the ledger lookup.
Both lookups use the ContractData query from the extracted import's decoded
key and current contract ID. The audited comparator derives the variant
ordering and the address and durability `MemCmp` inputs of 48 and 4.
The native budget bridge proves the error and resulting meter for either
charge. At any reached midpoint a failed address charge stops the search
with that native error and meter. For keys that decode to `RuntimeVal`,
the recursive ScVal model derives the order, depth exhaustion, scalar
`MemCmp` inputs, and vector and map `MemCpy` inputs. A failure propagates
through the key comparator before any durability charge. The theorem
assumes a projection of the native depth allowance and successful budget
borrows. ScVal forms outside the decoded model, canonical key conversion,
current-contract resolution and diagnostics remain projected.

The initial-snapshot theorem derives the arrays from the decoded transaction
footprint and encoded ledger inputs. It builds access rows RW then RO and
associates lazy bytes and rent metadata RO then RW. It proves count mismatch
returns before ledger-row work and links a successful admission to the
persistent lookup. A failed constructor prevents the lookup and retains
its post-failure meter in the model. The audited constructors model
allocation, search, replacement and rebuild, with key cloning and
comparisons outside the contract-address path supplied separately.
The meter in this composition covers the two map constructors and the
lookup. Outer invocation work, including resource decoding, the minimum TTL
guard and the initial snapshot clone, is outside that composition.

The post-mutation lookup takes its ledger and meter from the enforcing
write, delete, or reached TTL application. Failed insertions retain the
old rows with the post-failure meter, and the next lookup is skipped.
For a known ordered position, a successful lookup returns that exact
row even with metered comparisons. The legacy persistent renewal
derives its deadline from the lazy row and ledger clock, then threads
the updated rows and meter into a presence read of the same key.
Deadline overflow is checked even if the entry is above the renewal
threshold.

`nativePersistentTtlTrace` replaces each persistent renewal checkpoint
in the Pool Supply effects trace. The layout preserves the admitted Host
footprint and ordered keys. It reads canonical Pool persistent rows from
the typed store reached at each checkpoint, including writes earlier in
the trace. The shared XDR codec encodes new entries and replaces the value
of an existing entry while preserving its last-modified sequence and
ledger extension. Rows outside the supported key and value decoding
domain pass through unchanged. A successful renewal changes only the
matching slot's TTL. The signed failure theorem restores the pre-call
ledger, events, TTL and authorization state while retaining the meter
returned by the failed renewal and applying unwind refunds. The audited
durable-key allocation charge precedes footprint and ledger reads. Its
failure skips both reads and returns the native error and charged meter
to the same signed savepoint. For a live, uniquely selected row and
representable deadlines, the native expiry follows the same threshold,
clamp and no-shortening rule as typed renewal. The successful checkpoint
derives its reached read, checked deadlines and any write search from the
metered execution. The admitted-slot theorem recovers the slot from the
canonical ledger key and its parsed envelope. It transports distinctness
and comparator order from the admitted keys to every later projection of
the Supply store. The caller still supplies the admitted key and envelope,
key distinctness and comparator order at admission, typed footprint access,
and agreement on the maximum live ledger.

`nativePoolStorageTrace` meters durable key allocation and the enforcing
presence check before each Pool state write. The existing-entry branch
then meters a second lookup, which observes the reached row's XDR payload
and TTL under the projected order. An absent row skips that lookup.
The enforcing put tail meters the writable-footprint check, lazy-entry
allocation, and map insertion. A successful put replaces the ordered
row with the exact XDR payload and retained TTL from the typed write.
Lookup and put failures preserve native rows and roll back the signed
Supply savepoint with their pre-diagnostic error and post-charge meter.
On a successful replay,
`native_pool_supply_replay_matches_scan` threads the renewal and write
meters and ties the result to the store and event buffer from the
Aeneas-backed Pool scan. It derives typed write access from that scan.

`runPoolWriteWithEntryPreparation` composes those lookups and the put
with the audited lazy-entry read. A cache hit skips deserialization,
allocation, and first-read key verification. A first read charges
`ValDeser` on the observed encoded byte length, then allocates the
decoded 288-byte ledger entry before key verification. An exhausted
deserialization charge prevents replacement preparation and preserves
the durable rows. `runPoolWriteWithDecodedEntry` specializes the decoder
to persistent contract-address ledger rows, including sponsorship
extensions. It builds the compared key from the decoded address and
ScVal. The first-read key check charges the address and key clones,
including nested container copies. Replacement of an existing row
charges the whole-entry copy and visits the value before the key. A
failed clone preserves the ledger and the lazy cache obtained by the
read. On success, the replacement preserves row identity and metadata,
with decoded-entry allocation after SDK conversion and before the
enforcing put. The clone model is audited against Charon LLBC from the
pinned Host.

`cachedPoolSupplyTrace` adds the Params and State reads in source order
before the two TTL operations and the write. The SDK's presence check
skips the second key allocation on a miss. On a hit, the subsequent
`get` performs that allocation before the enforcing read. A first
successful decode memoizes the row, the TTL extensions retain it, and
the write installs the new decoded row. Later reads use the reached
cache. `cached_pool_supply_replay_matches_scan` relates the accepted
durable effects and event to the Aeneas-backed scan.

`NativePoolSupplyAccounting.runBatch` consumes the decoded batch argument
values after owner authorization and instance renewal. It runs the
metered reads and feeds their decoded values to the extracted Supply
preparation. It writes the resulting cache before computing the
snapshot and position mutation. The batch checks for a repeated market
after the write. It publishes only after all legs succeed. The Lean
proof links every accepted leg to the extracted accounting theorem
under its market invariants, and a failed batch restores the starting
durable effects while keeping the reached meter. The regression check
varies the stored cash and checks that the same deposit writes the
corresponding new cash, then checks TTL and ledger rollback after a
duplicate-market check and a late budget failure.

The accounting replay still takes the initial cache and conversion
charges at the SDK boundary, and materializes admitted ledger rows
from the typed store. General correspondence with the production
Host, exact contract error classification for all extracted accounting
failures, diagnostic charges, and event metering remain open.

`NativeControllerSupply.transactPublic` links the admission and
account/listing resolver, the SAC balance/transfer/balance sequence,
the Pool owner's child authorization and instance renewal, the
metered Pool accounting body, and the Controller writeback. Its
accepted-execution theorem identifies each ordered Pool mutation
with the measured balance delta, then applies the Controller's
position, spoke-usage and event writeback theorem to the decoded
child result. It returns the resolved account ID. A failure during
Controller writeback restores the savepoint from before admission,
with the reached Pool meter. The regression check executes the SAC
transfer through contract-invoker authorization before the metered
Pool write.

The linked mint theorem `accepted_public_supply_persists_pool_mints`
uses the Pool's floor-rounded mint for both the position increase and
the increase in the corresponding spoke usage. The Controller folds
duplicate payments into one market entry before funding. This gives
distinct input markets, so earlier Pool legs keep the Params and State
values of the remaining markets intact. Market invariants and admitted
read evidence are supplied on the ledger at public entry. The proof
carries them through admission, account resolution and price checks,
SAC reads and transfers, and Pool preparation. This uses contract
separation and the frame properties of linked price calls and token
authorization. Controller writeback preserves the market values committed
by the Pool.

A successful SDK read selects the ordered slot and reuses a coherent
cached value or decodes and memoizes the stored bytes. For an untouched
value, the read uses the original admitted XDR bytes even when its TTL
has changed. Initial agreement follows from the decoder projection
`admittedPoolStorageEntry` for distinct admitted keys. The batch
carries the read domains to later markets because earlier legs preserve
their stored values. Reads, writes and TTL renewals preserve cache
consistency. The two-market regression checks the four reached cache
entries against the final ledger.

The linked proof models Controller operations, token calls and Pool
argument decoding, owner authorization, instance renewal and result
encoding without deriving their charges. It still needs a general
native correspondence proof for the initial Pool cache, conversion
callbacks, admitted ordering, and the supported XDR decoder. The
native invocation admits ledger entries as encoded bytes. The
Controller's whole-unit isolation check can then call Pool
`get_sync_data` and read Params and State before the Supply child call.

`runPublicWithIsolation` computes the isolation order from the resolved
account and the aggregated payments. It starts with a cold Pool cache and
runs the shared metered Params and State reads and TTL renewals for each
market. It passes the resulting cache and meter to the same funding and
accounting code used by the linked Supply model. The successful isolation
step records the two decoded rows and preserves cache agreement on the
admitted read domain. The transaction theorem restores the ledger
savepoint with the reached meter on a failure.

A persistent TTL rejection now follows the computed native renewal receipt
from the reached ledger and meter. Both Params and State decode before
either renewal. A State TTL rejection includes the successful Params
renewal in its prefix. A failed isolation load stops before token funding.
A failed Pool batch stops before publication and Controller writeback even
after a successful prefix. The public SDK theorem carries either error and
its charged meter back to the original invocation savepoint, including
the authorization state. The Lean regression isolates allocation charges
and checks both renewal cutoffs.

For a failed state write, the reached clock and generated Supply preparation
determine the target and payload of the native write receipt. The same receipt
supplies the Host error and charged meter. The leg exits before building a
mutation or snapshot, and batch rollback discards successful earlier legs.
The public SDK theorem carries the failed batch back to the invocation
savepoint. The write conversion callback remains a model input.

The typed and metered Pool paths use the same source guard classifier.
After metered loading and renewal, a reached backing check, positive
deposit with zero minted shares, or entry ceiling returns contract code
123, 51, or 136 respectively. The leg keeps the meter from the reads and
renewals and exits before issuing a write. The repeated-market regression
checks that the second leg can hit the entry ceiling using the first
leg's staged write, before the duplicate check. Batch rollback restores
that write and its TTL. Unclassified extraction errors retain their
Aeneas error values. Checked ledger timestamp conversion fails with
contract code 33 after renewal and before accounting preparation.

The same classifier distinguishes overflow in the position share addition,
market share addition, and cash credit from other Aeneas panics. Each
overflow returns `MathOverflow` (33) after its successful prefix. The cash
witness includes the preceding entry ceiling check. The metered proof
retains the meter from market loading and rolls back earlier legs. The
regressions exercise each addition, the ceiling before cash credit, and
late overflow before decoding the next SDK entry.

After successful signed admission and funding, the public SDK spoke-cap
theorem takes the ordered mutations from the successful Pool call. The
Controller uses the reached listing, usage, position and post-Pool index
in the cap comparison. A reached cap failure returns contract code 311
and restores the original invocation state, including the funded Pool
effects and authorization nonce. The theorem retains the meter through
the Pool call. Controller finalization remains a typed effect.

The mint theorem derives Pool readiness from the transaction-entry
`PublicSupplyLedgerAdmitted` premise. That premise covers the deposits
and the Params and State reads for every market selected by isolation,
including a sole existing position when the rule inspects it. Account
resolution preserves the initial market values. The proof carries both
read coverage and cache agreement through the ordered isolation scan,
listings and prices, token funding, and Pool preparation. It ties each
mint to the Controller position, spoke usage, and event writeback.
Contract separation and the frame properties of linked price calls and
token authorization remain explicit premises. Native correspondence for
the prefix and charges outside the modeled reads remains open. The signed
native fixture replay checks specific executions.

### Replay native two-market isolation

The two-market fixture submits a new-account Supply through the native
Host with source-account authorization. It records the footprint, then
runs the enforcing invocation with encoded ledger entries and compares
its return, committed ledger, TTLs and events with the direct invocation.
The capture starts at enforcing admission.

```sh
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --linked-controller-wasm-dir /path/to/linked-deploy-artifacts \
  --linked-isolation --output /tmp/native-linked-controller-isolation.trace
```

Run `NativeSupplyReplay.lean` on that trace in the Lean environment below.
It checks the two `get_sync_data` call targets and measures both receipts
from the SAC balance pairs. It compares both Pool writes and ordered
snapshots with Aeneas, then checks the Controller event's account, market,
shares, supply index and receipt fields. It also checks the return ID and
the order of storage reads, TTL renewals and writes.
The four Params and State reads in isolation each charge one `ValDeser`.
Pool Supply reuses all four rows and accesses each State row again during
write preparation. All six warm accesses skip `ValDeser`. The replay checks
every observed charge and refund against the recorded cost schedule. These
results cover the captured two-market call.

To cut CPU inside the second Pool state write, rerun the recorder with
`--linked-pool-write-baseline /tmp/native-linked-controller-isolation.trace`
and a new output path. Use the same deploy artifacts and `--linked-isolation`.
The replay checks that the first write succeeded and that both attempted
write payloads match the Aeneas accounting from the accepted execution.
It checks the failed charge inside the second `put_contract_data`, both VM
refunds, and full native ledger rollback. The NFT mint and two funding
transfer events are all marked as failed, and the invocation returns
`Budget/ExceededLimit`.

Pass `--linked-pool-event-baseline /tmp/native-linked-controller-isolation.trace`
with `--linked-isolation` to cut CPU on the final 49-byte copy in the
Pool batch event append. The replay compares the Host append sequence to
the eight modeled charges. The cut occurs after both Pool writes and
confirms rollback of the ledger and the three previously staged events.
`sdk_supply_pool_batch_event_append_rolls_back` lifts any failed append
charge to the signed SDK savepoint with its reached meter. The model
starts with constructed event arguments. SDK object construction and
top-level native unwind remain separate from this theorem.

Pass `--linked-controller-event-baseline /tmp/native-linked-controller-isolation.trace`
with `--linked-isolation` to cut CPU on the same final copy during the
Controller batch event append. The replay checks the eight Host charges
after the Pool returned and compares the three completed Controller inserts
with the successful run’s typed keys and values.
The cut restores the ledger and TTLs, marks four prior events as failed,
returns `Budget/ExceededLimit`, and records the Controller VM unwind.
`sdk_supply_controller_event_append_rolls_back` covers the first failed
CPU or memory charge anywhere in the modeled append, starting with the
typed event produced by Controller writeback. The native fixture checks
one such cut. The model meters the append itself. Controller writeback,
argument construction, and import dispatch between the Pool return and
the append have separate native charges.

Pass `--linked-controller-write-baseline /tmp/native-linked-controller-isolation.trace`
with `--linked-isolation` to cut CPU on the final comparison in the
Controller position-map write. The replay compares all three typed inserts
with the successful run. In that run, the two usage amounts and the
position map use the extracted Pool mints. The four risk fields in each
stored position match its Controller event leg. The cut occurs after both
usage writes. It skips the Controller event and restores the ledger and
TTLs, with four prior events marked failed and one VM refund.

Pass `--linked-controller-conversion-baseline /tmp/native-linked-controller-isolation.trace`
with `--linked-isolation` to cut CPU on the last scalar copy in the
position map's conversion to a Host ledger value. The baseline trace must
contain typed inserts. The replay derives the normal conversion charges
from the typed keys and values. It also checks the ordered write, presence,
and TTL keys and both TTL policies in the successful execution. The
failure occurs after both usage writes
and before allocation of the new position-map entry. The invocation
restores the original ledger and TTLs, marks four prior events as failed,
and reports `Budget/ExceededLimit`.

Run the isolation recorder with `--linked-controller-warm` to execute a
second Supply into the same account and markets. The replay checks that
the position map was decoded before the Pool call, each usage row was
decoded after the Pool returned, and each replacement reused its decoded
row without another `ValDeser` charge. The written usage and positions
agree with the original rows and the extracted Pool mutations. Rerun
with `--linked-controller-warm-baseline` pointing to this trace to cut the
final scalar copy in the warm position-map replacement.

The Controller merge derives the storage operations and their typed
payloads. `controllerStorageCache := some cache` on
`transactSdkPublicAfterStorageAdmission` meters key and value conversion,
enforcing storage, and the event append. The writeback consumes the
supplied decoded cache, updates it after each replacement, and invalidates
deleted keys. The metered read model produces the decoded row used by the
warm write theorem. `sdk_supply_controller_storage_or_event_rolls_back`
restores the public savepoint for either reached error.

With `deriveControllerCache := true`, the SDK model starts with an empty
Controller cache and threads the decoded account rows through the Pool
call. The merge adds each usage row when it first reaches that key.
`runStorageReadWithRenewal` meters the renewal import body after a
present value passes the same typed decoder used by the SDK model.
Account metadata and portfolio maps use the user TTL window, and spoke usage
uses the shared window. Missing values and rejected decodes skip the renewal.
Malformed account metadata rejects before NFT ownership resolution. A failure
in the renewal body returns the reached error and meter.
The extracted mandatory account loaders now expose metadata, NFT owner,
and portfolio reads in production order. Supply maps metadata absence or
unresolved ownership to error 24. Ordinary Repay maps metadata absence
to error 13 and unresolved ownership to error 24. Repay uses the same
checked metadata read and TTL policy as Supply and only loads debt.
`loaded_supply_matches_extracted_account` composes the individual typed
effects into the generated account result.
The generated owner query also checks the configured NFT address, narrows
the requested account ID to u32, and accepts only a successfully decoded
SDK reply. The Host model decodes the NFT owner row before renewing it
with threshold 501120 and window 518400. The warm replay checks the same
NFT target as the initial mint, the exact owner key and returned address,
and the reached renewal import.
The owner's fast path skips manager and delegate storage. Other callers
reach the manager row under the shared TTL policy. An active manager
then reaches the account grant under the user TTL policy. The grant
must carry the current NFT owner before it can permit a new market.
`supply_spoke_mismatch_agrees_with_aeneas` compares the stored spoke in
the decoded ledger account with the same field in the extracted account
route. It relates the generated assertion to SDK contract error 310.
`sdk_supply_tracked_spoke_mismatch_rolls_back` restores the entry state
and retains the meter from the account reads, before any manager or grant
read. The compiled delegate test checks precedence with a malformed grant.
`accepted_sdk_public_tracking_uses_measured_receipts` connects a successful
tracked run to the typed account, measured receipts, Pool mutations, and
inline account ID. The writeback projection recovers the exact typed
positions, usage, event payload, and final store, including the TTLs
produced by the metered storage plan.
`sdk_supply_tracked_reads_or_writeback_rolls_back` restores the public
savepoint and returns the first reached modeled error and its meter.
With the same warm fixture, `--linked-controller-read-baseline` cuts the
position-map decode before Pool dispatch and the first usage-row decode
after Pool return. The replay checks the failed charge, VM refund, and
restoration of storage, TTLs and committed events.
`--linked-controller-read-ttl-baseline` cuts the user TTL import after the
metadata decode and the first shared TTL import after the usage decode.
The metadata cut stops before NFT ownership resolution. The usage cut stops
after Pool return and before Controller writeback.
`supply_compiled_malformed_account_metadata_traps_and_rolls_back` checks
the compiled Controller's `WasmVm/InvalidAction` and ledger rollback for
a non-map metadata row. The typed proof records the malformed decode as
`typeMismatch`.
Use `--linked-controller-delegate` with the warm fixture to capture a
valid non-owner grant. The replay checks the manager and grant payloads
in order. `--linked-controller-delegate-ttl-baseline` cuts each renewal
before Pool dispatch and checks the failed charge and rollback.
`--linked-nft-owner-ttl-baseline` cuts the NFT owner renewal in the
warm fixture. Replay checks that the nested `try_call` propagates the
budget error, both VM frames refund their remaining memory, and the
invocation restores the ledger without publishing events.
The tracked SDK path now meters the NFT owner read and its renewal using
the resolved child's storage context and a separate decoded cache.
`sdk_supply_tracked_nft_owner_budget_failure_rolls_back` connects a failed
renewal import to the public savepoint and retains its reached meter.
`sdk_supply_nft_cpu_cut_unwinds_child_then_caller` composes that rollback
with both suspended VM exits. Given their reached allocation histories and
an exhausted normal CPU budget, both error refills supply zero fuel, both
exit settlements fail, and each frame refunds its derived memory balance
after settlement. The native replay checks those CPU counters and refunds.
Deriving the reached frame histories for arbitrary native executions
remains open.
SDK return-value conversion, import front-end costs, and general native
correspondence remain open.

To capture the two failure paths, rerun the recorder with
`--linked-isolation-baseline /tmp/native-linked-controller-isolation.trace`
and a different output path. Use the same deploy artifacts. The recorder
sets each CPU cut one unit below the successful charge for the second
market's Params or State. Before event externalization it checks the
live Host storage map against the entry snapshot, including TTLs, and
checks that the internal event buffer has no committed contract events.

Lean replays both cuts. It checks which row reached the failed `ValDeser`,
the exact CPU threshold, and the two VM memory refunds after the failure.
Each refund follows a failed zero-iteration fuel settlement. The replay
checks the import-entry settlements, the zero refills on the failing
`get_contract_data` and `call` imports, and both actual Wasmi counters
before each VM exit settlement. It derives the refund amount from the resolved normal `MemAlloc` costs
attributed to the frame. It checks the transfer of the initial VM memory
charge from caller to callee, subsequent growth, and the remaining balance
at frame pop.
Both native invocations restore the ledger before `try_finish`. Event
externalization then reaches a `VisitObject` CPU charge and returns the
same `Budget/ExceededLimit` error at the embedder boundary. The capture
therefore distinguishes the initial read failure, frame unwind, and the
later finalization charge.

Add `--linked-isolation-memory-cuts` to capture a separate memory-limited
call at each of those same storage rows. Lean derives fuel from the
remaining CPU and the resolved instruction rate. Both refills supply
positive fuel and the traps consume zero. The first exit settlement still
fails because memory is over its limit. After the child frame releases
its allocation, the Controller settlement succeeds. The native finalizer
externalizes the failed NFT mint and returns the original invocation
error. The result contains no committed ledger changes or events.
`frame_refund_restores_memory_for_caller_settlement` proves those two exit
outcomes whenever CPU fits and the refund brings memory back within its
limit. The replay also checks the typed mint topics and data and all 16
normal finalization charges.

`isolation_memory_cut_publishes_original_error` composes that unwind with
the failed mint's normal metering and the extracted publication tail.
It proves that enough CPU and memory headroom after the two refunds pays
the full trace, and that publication then preserves the original
invocation error and returns empty ledger-change and encoded-event
vectors. The proof uses the fresh invocation's empty event buffer, the
mint shape derived from account creation, and the admitted native value
conversions and normal tracker shapes. Borrow contention, invalid Host
objects, and diagnostic shadow metering are outside this projection.

`native_charge_after_cpu_exhaustion` proves that a reached normal-mode
charge with valid tracker inputs still fails after CPU exhaustion. It
adds its CPU cost and leaves memory uncharged. This covers the reached
fuel-settlement and event-externalization charges independently of their
captured amounts. The replay uses the same frame accounting operations as
the proof. A correspondence theorem for the Host's frame lifecycle across
arbitrary executions remains open.

`native_refund_matches_supply_meter` connects the extracted Host
`BudgetDimension::refund` to the Lean meter update for any refund amount.
It preserves the CPU and shadow counters, the memory peak, and the tracker.

`NativeSupplyUnwind` connects the extracted Protocol 28
`FuelRefillable::return_fuel_to_host` to that error path. For a reached
store whose consumed-fuel read succeeds, the extracted method returns
`Budget/ExceededLimit` and skips the reset. The matching refill proof
shows that a clean caller with exhausted CPU receives zero. The pinned
Wasmi caller proof derives both zero counters after an entry reset and
zero refill. `import_error_refills_zero` connects the modeled import
error path to the no-op refill. It starts at the reached successful
dispatch entry and takes the trace, augmentation, and escalation results
as premises. The public theorem composes
the Supply savepoint with any number of modeled VM settlements and
refunds. For a new-account Supply that exhausts CPU at an isolation decode,
`new_account_isolation_cpu_failure_finalizes_failed_mint` derives the
event from account creation and the successful isolation prefix. It
derives the exhausted CPU meter from the selected row's XDR length,
lookup meter, and resolved charge. `normal_charge_exceeded_lanes`
distinguishes rejection before charging memory from rejection after
charging both resource lanes. Rollback
leaves the mint in the internal event buffer with failed status and
restores the original committed event list. The first contract event's
topics lookup incurs `VisitObject` before data conversion or output.
It returns `Budget/ExceededLimit`. The theorem gives the resulting normal
CPU and memory counters. `reachedVmBalances` derives the refund amounts
from the admitted allocation sizes and the resolved `MemAlloc` schedule.
It reconstructs frame balances in pop order from outermost-to-innermost
successful pushes. The root Host frame starts with zero VM memory. For
VMs suspended in the failed imports, the proof derives the refill from
the meter reached at each return. Every exit settles zero fuel, so
finalization adds only the CPU cost of `VisitObject` after the failed
read. The more general unwind theorem still supports nonzero fuel.
The suspended-import model receives the open VM sequence and the sizes
of successful normal-mode allocations. Failed instantiation, failures
before the reached pop, and deriving that sequence from general Host
execution remain open.

The frame-memory projection follows the reviewed Protocol 28 Charon LLBC
from the resource limiter through `MemAlloc`, the caller balance transfer
in `call_contract_fn`, and the refund at `pop_context`.
With `--aeneas`, the audit also translates the source-checked remaining
memory calculation, growth admission, stack-top update, reclamation and
zero-refund guard. The growth projection uses the full `usize` width of
the audited x86_64 Host. Compile
`NativeFrameMemory/Code/Types.lean` and `Code/Funs.lean` under the output
`proof` directory, then add that directory to `LEAN_PATH` when checking
`NativeSupplyFrameMemorySource.lean` after `NativeSupplyUnwind.lean` and
`NativeVmSetup.lean`.
`sdk_nft_cpu_cut_uses_extracted_frame_balances` supplies both refund amounts
to the rollback theorem from the translated balance updates.
`native_memalloc_at_admitted_growth` uses the generated native budget
charge at the byte count derived from the request. Rejected requests
leave the meter and stack unchanged. A rejected charge retains the
reached meter but leaves the stack unchanged. A successful shadow charge
leaves the stack unchanged. A successful normal charge attributes the
resolved memory cost to the active frame. The projected charge path
assumes available budget and stack borrows and a successful memory-cost
lookup where reached.

`growth_requests_determine_pop` derives a popped frame's balance from
successful request sequences on either side of the modeled frame push.
These sequences supply the original current size, desired size and
optional maximum. Linked and signed fixtures now capture those arguments
at the native limiter, along with its remaining normal memory limit and
return. The replay derives the available memory from its running meter,
then checks that admission, the exact `MemAlloc` input, the limiter
result and frame attribution agree before replaying the refund. Older
traces without request rows still check the recorded charges and refunds.
Deriving the request sequence and its interleaved effects from general
Host execution remains open.

Use the warm trace with `--linked-nft-growth-baseline` and the same artifacts
to cut NFT instantiation at the raw size guard, the MemAlloc CPU lane and the
MemAlloc memory lane. The last cut leaves precisely enough normal memory for
the requested bytes but fewer bytes than the resolved MemAlloc cost. All three
grow failures become nonrecoverable `Budget/ExceededLimit` at the Controller
`try_call` and leave zero committed ledger changes or events. The replay checks
that the NFT frame never pushes, and that only the suspended Controller settles
and refunds. Its zero-fuel settlement succeeds at the guard cut and fails at
both metered cuts before refunding.

`nft_growth_failure_settles_parent` supplies the failed NFT entry observation
and retained meter to `sdk_supply_nft_entry_failure_rolls_back`. This modeled
composition assumes a reached growth request after NFT target resolution and
the caller's frame balance. The native fixtures calibrate that boundary for
the three concrete cuts.

For the cold NFT path, the same source audit projects the two native
code-cost methods into ordered charge plans for V0 and V1. Lean checks the
cost discriminants against the native budget enum. In the V1 path the
selected metadata drives ten parsing charges and ten instantiation charges,
including the two instantiation costs with no input. The source projection
also checks the import filter and charge plan. Lean counts unique function
symbols with both UTF-8 name lengths below ten bytes. The Host charges
that collection once before linker registration and again after the
instantiation charges, before protocol admission.

The linked recorder compares the selected ledger cost inputs with both
reached methods, and Lean checks their charge order and payloads before
replaying the limiter and Controller refund. It decodes the reached NFT
instance and ContractCode ledger rows as XDR, checks that the instance's
executable hash names the requested code key, and derives the code length
and V0 or V1 metadata from that row. The embedded contract payload is opaque.
The replay checks the declared-size key construction, cold deserialization
and key verification, and the code and metadata clone charges.

`coldNftCodeLoader` composes the resolved instance with the native ordered
footprint and ledger lookup, cold lazy decoder, key verifier, and metered
clones. It supplies the decoded metadata to `coldVmSetup`. To test the
code-read error, pass a successful warm trace containing the code row to
`--linked-nft-code-baseline`. To cut the preceding instance row read, use
`--linked-nft-instance-baseline` with a warm trace containing its instance
key and row. Both cuts exhaust CPU at the selected row's `ValDeser`, return
`Budget/ExceededLimit`, and refund the Controller before publication. The
instance cut stops before the NFT code key is built.

Pass a successful warm trace with typed import declarations to
`--linked-nft-import-baseline` to cut CPU on each of the three collection
charges at both stages. Replay checks the typed declarations, the exact
charge and failing CPU dimension, the lack of an NFT frame, and the
Controller's settlement and refund with zero committed ledger changes or
events. The general model retains the meter at the first rejected charge
and carries it through the suspended Controller's unwind.

`setupColdNftOwnerVm` composes the resolved call target, metered cold
instance read and clone, one typed owner argument, cold code load, and
the parsing, import and instantiation charge plans. Native replay checks the
instance key, cold decode and key verification, argument allocation,
and contract-ID clone before the code read. The general model starts at
the resolved call target and admitted enforcing-mode maps, with enough
depth for instance key verification. The parser supplies typed declarations.

Cold NFT protocol admission is derived from the typed imports and contract
and ledger protocols. The source audit checks the shared ABI and protocol
table against the pinned `env.json` in Host registration order. Its 61
bounded entries determine admission. Charon and Aeneas project the native minimum and
maximum comparisons. Lean checks the exact `WasmVm/InvalidAction` boundary
error and its recoverable `Context/InvalidAction` reply through Host
`try_call`. The linked trace checks the compiled Host table and its
accepted verdict. The pinned Host's `test_host_protocol_gating_for_wasm`
exercises both rejection directions.

The same table selects the registered Host imports and gives each
function's arity. Lean proves that selection has unique keys and checks
the first missing definition, wrong kind, or mismatched signature in
Wasmi import order. The source audit checks the dispatch wrapper's i64
ABI and projects Wasmi's ordered error branches from the pinned archive.
The model applies the protocol gate before the ABI checks and maps linker
failures to `WasmVm/InvalidAction`. In separate linked runs, the recorder
reuses the replacement NFT hook with `--linked-nft-link-error missing`
or `--linked-nft-link-error signature`. The two fixtures successfully
parse at protocol 28 and declare either an unknown module or `x._`
with zero parameters. Both failures recover through the existing
Controller `try_call` path and roll back before Supply accounting.

Cold setup also checks the typed parser outputs before the first
import-symbol collection. The model checks each function export in
order, with its result limit before its parameter limit, then checks the
first interface metadata entry against production Host protocol 28 and
the current ledger. The source projection checks the Host comparisons
and exact error mapping, including missing metadata, XDR failures, and
ledger and prerelease mismatches. The model takes Wasmi parser success
and XDR decoding outcomes as typed observations. The linked runs for
`--linked-nft-admission-error metadata` and
`--linked-nft-admission-error export-limit` use a protocol 29 fixture or
a fixture with 33 export parameters. Lean replays both native failures
before import collection and checks the Controller refund and
`AccountNotFound` rollback.

The linked rejection trace supplies the pinned Host's existing
`wasm_module_calling_protocol_gated_host_fn(19)` test artifact via
`--linked-nft-protocol-fixture`. To produce the artifact, use a temporary
checkout of the pinned Host and write that helper's result to a file
from `test_host_protocol_gating_for_wasm`. The recorder rewires only the
test invocation's Position NFT executable, using the new code hash and
matching read-only ledger row. The Host rejects the retired import
before pushing an NFT frame. The trace checks that the original Supply
arguments and configured NFT are the same as in the accepted run.

The extracted Controller turns the SDK's outer recoverable error into
an absent owner before loading either position map. For a reached panic
import, the Lean model uses the refilled fuel grant and the accepted Wasmi
block charges, settles the fuel, charges `fail_with_error` dispatch, then
models the final settlement and Controller refund. Both the fully funded
`AccountNotFound` path and the dispatch CPU cut return zero committed
changes or events. Pass the successful rejection trace to
`--linked-nft-protocol-baseline` to reproduce the dispatch cut, which
returns `Budget/ExceededLimit` before the Host panic body is entered.

Add `--linked-nft-wasmi-crate` with the Wasmi crate archive pinned in
`Cargo.lock` to record the resumed Wasmi block requests and actual
decisions. Use that instrumented trace as the baseline for another run
to exercise every reachable fuel threshold in the resumed segment.
Lean evaluates each request from the refilled grant with the same
counter step as the extracted Wasmi fuel method. A rejected request
leaves the counters unchanged and stops the segment. Exit settlement
bills only the accepted prefix. In the linked fixture, the two resumed
blocks cost 74 and 71 fuel. The cuts grant 73 and 144, settling zero
and 74 fuel respectively and returning `Budget/ExceededLimit` with one
Controller refund and zero committed changes or events. The block
sequence comes from native execution. General derivation of the sequence
for every input and parser correspondence remain open.

After import resolution, the typed initialization model checks active
table elements, active data ranges, and the optional start function in
Wasmi order. The source projection checks the range decision and the
Host's error mapping. The replay derives memory ownership from the
successful growth charge. A late instantiation failure retains that
allocation on the suspended Controller, because the Host transfers it
only after successful instantiation. The Controller recovers through
`try_call` and refunds the combined balance on rollback. Reproduce
these cases by passing a replacement module and
`--linked-nft-instantiation-error start`, `data`, or `elements`.
The segment cases also require `--linked-nft-wasmi-crate` to record the
evaluated ranges. This model takes the resolved ranges, capacities, and
start function as typed observations. General correspondence for global
and offset evaluation, successful initialization writes, and the
remaining Wasmi allocation and instantiation paths remains open.

On successful initialization, Lean derives the NFT frame's opening
balance from admitted growth and the Controller's pre-instantiation
mark. The return model settles the child's consumed fuel, refunds the
child's actual balance, and restores the Controller's original frame
balance. The native `--linked-nft-owner-success` replay pairs each NFT
import and refill with its next settlement, checks the owner read and
renewal in the same Supply run, and checks that the Controller resumes
only after the child refund. The warm fixture consumed 3,964 fuel
across five imports and the final settlement, and refunded 1,114,128
bytes from the NFT frame. The final Wasmi fuel counters remain
observations.

The owner body is now connected to the pinned OpenZeppelin
`stellar-tokens` implementation. The source audit verifies the
Position NFT's `Enumerable` dispatch through to `Base::owner_of`, the
SDK's persistent presence check and get, and the 501,120/518,400 TTL
policy. Charon and Aeneas project the decoded-owner decision. The Lean
body derives the owner and renewed ledger from the native storage
operations and passes that pair to the child settlement and refund.
The storage-operation meter starts at the reached storage boundary.
Interleaving those operations with the full instruction and import-
dispatch schedule still requires correspondence.

The `--linked-nft-owner-errors` recorder changes only the test Owner
row in two warm enforcing runs. Absence stops before the get with NFT
`NonExistentToken` (200). A malformed value reaches SDK conversion
and traps with `WasmVm/InvalidAction`. In both runs the NFT skips TTL
renewal and the Controller returns `AccountNotFound` after both VM
refunds, with all ledger changes and events rolled back.

The finalization projection follows the reviewed Protocol 28 Charon LLBC
from `try_finish` through event externalization, topics conversion and the
object visit. It starts after a successful event-buffer borrow and projects
diagnostic work onto the shadow budget. The native recorder checks the
failed mint before finalization and the topics lookup before the exact
failing charge on both isolation cuts. Recreate the reviewed declarations
with the pinned Charon toolchain.

```sh
python3 verification/aeneas/integration/audit-native-supply-unwind.py --scope events \
  --host /path/to/rs-soroban-env --charon "$AENEAS_HOME/charon" \
  --output /tmp/lending-event-finalization
python3 verification/aeneas/integration/audit-native-supply-unwind.py --scope frame-memory \
  --host /path/to/rs-soroban-env --charon "$AENEAS_HOME/charon" \
  --aeneas "$AENEAS_HOME/aeneas" --wasmi-crate /path/to/soroban-wasmi-0.31.1-soroban.20.0.1.crate \
  --output /tmp/lending-frame-memory
python3 verification/aeneas/integration/audit-native-supply-unwind.py --scope imports \
  --host /path/to/rs-soroban-env --charon "$AENEAS_HOME/charon" \
  --output /tmp/lending-import-fuel
python3 verification/aeneas/integration/audit-native-supply-unwind.py --scope publication \
  --host /path/to/rs-soroban-env --charon "$AENEAS_HOME/charon" \
  --aeneas "$AENEAS_HOME/aeneas" --soroban-lean "$SOROBAN_LEAN_ROOT" \
  --output /tmp/lending-publication
```

Extract the settlement and refill methods from the Protocol 28 Host and
the Wasmi crate pinned in lending's Cargo.lock. This uses Soroban Lean's
existing fuel models.

```sh
python3 verification/aeneas/integration/extract-native-fuel.py \
  --host /path/to/rs-soroban-env --soroban-lean "$SOROBAN_LEAN_ROOT" \
  --wasmi-crate /path/to/soroban-wasmi-0.31.1-soroban.20.0.1.crate \
  --aeneas-home "$AENEAS_HOME" --output /tmp/lending-native-fuel
```

Build the generated Lean packages in `/tmp/lending-native-fuel/proof` and
`/tmp/lending-native-fuel/wasmi-proof` with `lake build`. Add both
`.lake/build/lib/lean` directories to the lending `LEAN_PATH` and compile
`NativeSupplyUnwind.lean` after `NativeSupplyBudget.lean`,
`NativeControllerSupply.lean`, and `NativeSupplyFrameMemory.lean`. Audit
the modules with `#assert_standard_axioms NativeSupplyFrameMemory` and
`#assert_standard_axioms NativeSupplyUnwind`.
To check `NativeSupplyPublication.lean`, compile the publication output's
`NativeInvokePublication/Code/Types.lean`, `Code/Funs.lean`, and
`Bridge.lean` in order with the publication `proof` directory in
`LEAN_PATH`. Then check `NativeMintFinalization.lean` and
`NativeSupplyPublication.lean` with that same path. The extracted fresh
durable row builder checks error order, rent and TTL metadata. The
lending nonce lemma supplies the serialized entry and TTL from the storage
receipt, with buffer identities standing for the encoded key, value and
hash. The native traversal and its effect meters remain separate.

The storage proof also covers the warm write branch for arbitrary reached
meters on the admitted ledger domain. `prepared_supply_write_uses_loaded_cache`
ties the market selected by extracted Supply preparation to the loaded State
row, including writes that later fail. `warm_admitted_pool_write_execution`
proves that a lookup can fail with its reached meter or find the existing
row. In the latter case the replacement starts with the cached row and
the lookup meter, skipping lazy XDR decoding, decoded-entry allocation,
and decoded-key verification. The replacement's clone, conversion, and
enforcing put retain their charges. For a cold decode,
`native_lazy_deser_budget_matches` ties `ValDeser` at the encoded byte
length to the pinned Rust budget result and guard writeback.

A failed `ValDeser` leaves the reached cache intact and stops before XDR
decoding, entry allocation, key verification, or value conversion.
`public_isolation_deser_failure_rolls_back` and
`public_pool_deser_failure_rolls_back` lift that error through any
successful isolation or Pool leg prefix, respectively. Both return the
public entry savepoint and the meter at the failed charge. These
theorems cover the modeled execution up to the failed charge. Whole
invocation metering, including subsequent native VM unwind, remains
outside their scope. The Lean regression cuts the second Pool market's
Params and State decode charges after the first market has written and
checks that the write and its TTL changes roll back.

### Capture native Supply calls and charges

The native fixture recorder instruments a temporary copy of the exact Host
crate from `Cargo.lock`. It records the XDR values already produced by native
ledger reads, writes and event externalization. Each metering row includes its
resolved constant and scaled-linear terms, cost input, normal or shadow mode,
and before/after counters. The recorder checks ordered authorization, TTL,
storage, event and rejection calls. The rejected fixture performs two
speculative market writes before returning contract code 16, and the native
fixture checks the original TTLs, state and event log. The recorder changes
neither the registry nor the workspace dependencies.

```sh
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --output /tmp/native-supply.trace
```

Build the Pool bridge and linked Controller modules below, including
`NativeControllerSupply` and its nonce dependencies for the metered
authorization replay. With the same
`LEAN_PATH`, including the directory containing the compiled bridge and
Controller modules, build the shared frame-memory and mint finalization modules and run the
replay from `verification/aeneas/lean`. Use the same `audit_dir` already
included in `LEAN_PATH`.

```sh
lean -DwarningAsError=true -R ../integration -o "$audit_dir/NativeSupplyFrameMemory.olean" \
  ../integration/NativeSupplyFrameMemory.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/NativeVmSetup.olean" \
  ../integration/NativeVmSetup.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/NativeMintFinalization.olean" \
  ../integration/NativeMintFinalization.lean
lean -DwarningAsError=true --run ../integration/NativeSupplyReplay.lean /tmp/native-supply.trace
```

The Lean replay carries forward normal and shadow CPU and memory counters,
checks logged resets, applies any logged saturating memory refund, and
verifies the next observed counter and peak. It also checks the ordering of
dimension charges and the exact exhaustion result. The metered rollback
theorem retains charges and applies unwind refunds to the retained meter
while restoring the starting ledger and events. The native Rust fixtures
record no VM linear-memory refunds.

The three executions cover normal success, duplicate rejection and a CPU
budget cut after a speculative state write. The budget fixture uses an
explicit enforcing-mode mock authorization entry and checks that Pool data,
instance and market TTLs, and events roll back. An exploratory run with
recording-mode mock authorization failed the TTL assertion when enforcement
emulation on frame pop was also exhausted. The enforcing-mode trace is
the rollback evidence. Neither fixture uses an actual account signature.

The signed fixture deploys a freshly built Pool executable into the pinned
native Host. It installs a real classic-account Ed25519 credential and
invokes the production `HostFunction::InvokeContract` entry. This entry
provides the outer frame that owns initial VM memory until it can be
transferred to the Pool frame and refunded.

```sh
stellar contract build --package pool
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --signed-wasm target/wasm32v1-none/release/pool.wasm \
  --output /tmp/signed-supply.trace
```

Pass `/tmp/signed-supply.trace` to the Lean replay command above. It
reconstructs the authorization digest from the signed SDK arguments, checks
it against the native Host digest, verifies the signature with Soroban Lean's
classic-account model, and checks nonce consumption, expiration and reuse.
The trace replays normal and shadow charges and VM refunds for each outcome.
The duplicate-market run sees a successful temporary nonce write and two
speculative accounting writes. A separate CPU cut fails after one
speculative accounting write and returns `Budget/ExceededLimit`. Both
runs refund VM memory and restore the nonce and the market state. A
two-market batch then commits using the same nonce. Subsequent
reuse returns `Auth/ExistingValue`. An expired signature returns
`Auth/InvalidInput`, and an invalid signature on an expired credential
returns `Auth/InvalidAction` first.

Replay decodes captured storage rows and timestamps, executes the extracted
Aeneas Supply legs, and compares full write, return, and event payloads. For
duplicate rejection it verifies that the second leg read the first leg's
write. The accepted replay follows the signed vector for its inputs and
length and checks that every leg belongs to a distinct market.

The signed rollback theorems quantify over any modeled authorization prefix
and Supply checkpoints. They preserve the original ledger, authorization
trackers and nonces on failure, retain the charges incurred before the
failure, and apply the unwind refunds. The native fixtures validate concrete
executions of the pinned Host. The general derivation of the Host's charge
and effect trace from the source call for all inputs remains open. Lean
checks the exact traps for missing Params or State, checked timestamp
overflow, and checked addition overflow in a position, the market share
total, or cash. The shared entry-ceiling proof decides both share and
half-up value limits on the post-mint cache. The metered Pool model returns
contract error 136 and rolls back any successful prefix when the comparison
fails. One public SDK theorem propagates a reached guard, scaling,
checked-addition, or accrual publication error and restores the invocation
savepoint, including token funding and the signed nonce, while retaining
the meter reached by the rejected leg. The native Pool tests
exercise the ceiling after an earlier staged write. For Supply mint
scaling with market decimals below 27, the proof checks whether the asset
rescale fits before testing the supply index. Overflow returns 33, even
when the index is zero. A zero index after a successful rescale returns 55.
The source batch proof excludes that zero divisor when the cache loaded
from the market satisfies the accrual invariant. It derives positivity from
the generated synchronization code for every elapsed time.
For a positive index, the shared floor-division proof shows that the
narrow and widened paths return the exact representable quotient or fail
the checked narrowing. A quotient outside `i128` returns 33, even when
the rescale fit. The source and metered batch proofs discard the entire
batch's effects in all three cases. The native regression checks the
error order and rollback after a successful leg on another market.

After successful metered market reads and renewals, the reached Params
and State determine the cache used by the generated accrual loop.
On the stored market invariant, the loop terminates, preserves the
accounting bounds, and returns a ceiling bit obtained by folding the
actual chunk results. The synchronized cache then computes a nonnegative
backing shortfall without arithmetic failure. The metered Pool model
stages the exact `market / value_ceiling` contract event before the
backing check and state write when that bit is set. Its batch savepoint
discards the event along with writes and TTL changes on any later error.
The native regression checks the event's market-key payload in the
failed-call buffer and its absence from committed events. The separate
Host append check starts with decoded topics and data. It models the
frame's contract-ID copy, the bytes object allocation, and the event
buffer append as eight ordered charges. A native regression checks the
five copy and three allocation charges and their aggregate inputs.
The metered Supply runner derives the event payload from the reached market
and runs 45 normal Host charges before backing validation and the market
write. These cover the long topic symbol, the topics vector, the two-field
payload map, the four Host dispatches, argument and return-object checks,
and the eight append charges. For any supplied schedule and starting meter,
Lean characterizes a failed sequence by an accepted prefix and the first
failed charge. The extracted Protocol 28 budget code supplies the exact
error and reached meter when its borrow is free at that checkpoint. The
Pool batch and public Controller theorems use that charge failure to
restore their savepoints. The metered batch check cuts each charge by CPU
and memory and confirms that sufficient budget reaches the subsequent
`MarketCeilingReached` error with the event rolled back.

To capture this SDK publication sequence against the locked Protocol 28
Host, pass a fresh optimized Pool build to the trace tool. The fixture
checks the exact failed-call event and ledger rollback. The trace lists
ordered cost kinds, iterations and inputs for Owner retrieval and the event. Guest
instruction fuel, later event externalization and general production Host
correspondence remain outside this check.

```sh
stellar contract build --locked --package pool --optimize --out-dir /tmp/pool-ceiling
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --ceiling-wasm /tmp/pool-ceiling/pool.wasm \
  --output /tmp/pool-ceiling/trace.txt
```

## Controller Supply

[ControllerSupplyHost.lean](ControllerSupplyHost.lean) starts at the deposit
funding stage of Controller Supply. It selects the token contract identified
by the market key and threads a common ledger through the token's balance,
transfer and balance client calls. The calls use Soroban Lean's Stellar
Asset Contract and its authorization frames. Charon and Aeneas translate
the checked signed subtraction directly from the production Rust helper.
The resulting amount is passed unchanged to the Pool Supply entry. The
single-leg theorem relates the Pool's cash increase to the two observed
balances and the Pool share increase to the returned position mutation.

The batch model keeps the ordered token calls and the Pool call in a common
transaction. It encodes the measured entries with the shared SDK value
model, uses the Pool owner check and ledger accounting theorem, and hands
the ordered mutations to Controller writeback. Its rollback theorem
restores the shared starting state on rejection, including when a later
stage rejects after funding. The writeback proofs show that the
production Controller computes its spoke increment from the returned
position, adds exactly the Pool's minted shares, and checks the cap
using the returned supply index and asset decimals. The debt side of
the usage row is preserved. The storage model proves the exact SDK
usage payload and shared TTL operation, including the empty-row delete
branch and preservation of other entries.

Charon also extracts the production decision to encode a supply position
or remove it at zero. Lean relates the Pool mutation's nonzero balance
to the ordered-map lookup.
The modeled storage finalizer writes the buffered spoke rows first, then
writes or removes the account's supply map and renews the four live
account keys. The proof shows that account writeback and renewal preserve
the stored spoke values.

The concrete Controller finalizer decodes the canonical Pool return,
then merges the results in payment order. It reads the old scaled balance
from the in-memory position map, the cap from the admitted listing
snapshot, and the previous usage from persistent storage or the usage
cache. It runs the extracted checked subtraction and cap guard with the
Pool's returned balance, index and decimals, then persists the positions
and usage and appends the Controller position batch. Lean proves the
exact cap error for an otherwise valid sum above the rational cap.
The funded transaction theorem also covers rollback when merging a
successfully executed Pool batch fails. The
event uses the measured amounts from the funded entries and balances
and indexes decoded from the Pool return. The modeled public result is
the resolved account ID. The native linked top-up checks the full event
payload, its order after the Pool market batch, and the same account ID.
The linked cap fixture checks acceptance up to the cap, followed by
rejection and unchanged ledger and committed events one unit above it.

Risk refresh uses the admitted listing, the stored tuple (or listing
defaults for a new leg), and the returned Pool balance. It caches the
returned indexes as each leg is merged. For an indebted position when
the proposed tuple favors liquidators, the Controller replaces that leg
in a hypothetical portfolio and runs extracted risk totals. It loads
missing prices from the configured aggregator before requesting missing
indexes from the configured Pool. The Pool index view now reads the live
Params and State, renews both TTLs, and runs Charon/Aeneas's extraction of
`simulate_update_indexes` at the checked ledger timestamp. Lean proves
that successful results preserve request order, ledger values, and
events, and that failures restore the view savepoint. For markets in the
accrual domain, the extracted simulation terminates and preserves the
index bounds without decreasing either index. The linked fixture checks
that the compiled view returns an accrued index while leaving stored
debt-market data unchanged. Prices already fetched during initial
admission and indexes returned by earlier legs stay cached. Lean checks
the inclusive 1.05 gate and that the extracted refresh preserves the
Pool balance while applying or retaining the liquidation tuple. The
linked fixture exercises both sides of that gate and a stale price
failure after the Pool update that rolls back the ledger and events.

The public entry model starts with typed SDK arguments and constructs the
authorization frame from those arguments. It reads the instance pause
flag, runs source-account or invoker authorization, reads the temporary
flash-loan flag, then runs the extracted Controller payment aggregation.
The aggregation proof supplies the first exact payment error and the
first-appearance order and sums on success. The composed model checks
the configured Pool before funding and builds requests from those exact
keys and amounts. Each funded leg measures the receipt before reading
the old scaled balance from the resolved account map, with a zero balance
for an absent position. The batch proof ties every funded entry's market
and starting balance to that map lookup. A later modeled
failure restores the ledger from before admission, including effects
from the resolution stage.

The linked entry resolves each Stellar Asset Contract by the address in
its payment key and builds Controller writeback from the resolved account
and admitted price cache. The contract registry supplies the executable
contexts. It takes no separate per-payment token list or writeback callback.

For existing accounts, the resolver reads Controller metadata, the
configured Position NFT owner, and both position maps. The modeled NFT
owner read uses the OpenZeppelin `Owner` key and its owner TTL policy.
The resolver checks the requested spoke and uses the live owner to
validate active manager grants. A stale grant leaves only third-party
top-up rights. Lean proves that an admitted third party can touch only
keys in the loaded supply map. The resolver also fixes the account ID,
owner, spoke, mode, and initial map supplied to writeback. The model
assumes canonical stored values and a registry that identifies the
production Position NFT implementation at the configured address.

[ControllerSupplyMarkets.lean](ControllerSupplyMarkets.lean) adds the
existing-account market gates in source order. It reads the live position
limit, identifies new slots, and checks whole-unit isolation using the
configured Pool's Params and State with market TTL renewal. It then
reads and checks the hub, spoke, and listing flags. An indebted account
requests prices only for new assets. The model fixes the configured
aggregator, export, token keys, and required price result rows, and uses
the linked call's returned error. Lean proves that an admission failure
prevents funding and restores the pre-invocation ledger. The aggregator
engine itself is a linked-call input.

[ControllerSupplyCreation.lean](ControllerSupplyCreation.lean) connects the
new-account branch. It reads the live spoke and configured Position NFT,
authorizes the Controller as minter, and models the counter, ownership,
balance, enumeration, mint event, and TTL updates in the mint. Lean ties the
created Controller metadata and account ID to the token returned by that
mint. A listing or price rejection after mint restores the pre-invocation
ledger. The linked test checks the returned ID, raw NFT ownership and
balance, Controller metadata, TTL deadlines, and mint event payload and
order. It also checks that a listing rejection rolls back a tentative mint.
The model uses canonical initialized storage and the configured Position
NFT implementation.

[ControllerSupplySdk.lean](ControllerSupplySdk.lean) starts at Soroban
argument words. It checks the outer SDK arguments and retains the raw
payment vector for the authorization frame. The payment loop decodes one
element at a time and uses the extracted payment step. Lean proves that
authorization precedes element decoding, a nonpositive payment or
overflow stops the loop before the next decode, and the admitted batch
comes from the original vector. The SDK model then runs the linked
Controller flow and encodes the returned account ID.

The classic signed path uses Soroban Lean's authorization manager for the
Controller and the token transfer frames, including signature validation
and nonce consumption. The outer savepoint restores the pre-invocation
state if a later step or return encoding fails. The linked tests exercise
malformed payment ordering and a real signature whose nonce is restored
after a late cap error and committed on a successful retry.

[SupplyPriceAggregator.lean](SupplyPriceAggregator.lean) connects direct
Reflector sources, including two-source configurations. It loads and renews
the oracle rows, requests spot prices or TWAP history and resolution from
each configured provider, and uses extracted production normalization,
freshness, tolerance and midpoint arithmetic. For two usable readings the
quote reports the earlier oldest-sample timestamp and checks the spread
between the newest samples. The model establishes exact results for
unreadable pairs and gives staleness priority over deviation and sanity
errors. A rejected request restores the savepoint. Native regressions
exercise the stale-oldest TWAP path and a Spot/TWAP pair whose rejected
price restores the spot provider's storage. Provider execution and
other aggregator configurations use the linked registry.

The linked SDK success theorem,
`ControllerSupplySdk.linked_supply_commits_measured_accounting`, starts at
the four SDK argument words. A successful invocation exposes the configured
account and price resolution, token balance deltas in transfer order, Pool
authorization and TTL renewal, and the sequential Pool storage writes.
Controller finalization consumes the decoded Pool mutations in order.
Each merge uses the preceding position map and spoke buffer, the actual
admitted listing, and the Pool's returned index and decimals. A successful
step preserves the Pool's returned share balance through risk refresh,
adds the exact difference from the decoded old position to spoke supply
usage, and leaves spoke debt usage unchanged. The updated supply usage
is at or below the scaled cap computed from that listing and the live
Pool index and decimals. Host conversion validates the stored position
map before renewal, and new accounts start with an empty map. The ordered
map proof combines with distinct encoded keys to show that earlier
merges preserve the old position read by each later leg. The SDK theorem
gets those starting values from the measured funding batch. The Pool
scan rejects repeat snapshot markets. Under the market invariants,
accrual and settlement preserve the requested market identity. This
gives distinct Controller map keys when the address codec round-trips
the batch assets. The SDK theorem uses the same mint from each Pool
accounting witness as the increase in the corresponding Controller spoke
usage row. This is the row read, updated, and buffered by the merge.
The finalizer persists those buffers and emits the corresponding batch
event. The SDK
encodes the resolved account ID in the return. The accounting proof assumes
the invariant for the tracked markets in the ledger at entry. It carries
that invariant through caller authorization, existing or new account
resolution, listing and price checks, and token funding. The Controller
and registered Position NFT must have storage namespaces distinct from
the Pool. The modeled Reflector route preserves Pool rows if successful
provider and fallback calls preserve those rows. The funding proof
requires the authorization callback to preserve contract-data storage.
The linked Classic callback satisfies this property while updating
trackers and consuming nonces. The two SAC balance reads and transfer
also preserve the Pool's Params and State rows.
The proof carries the invariant through Pool instance TTL renewal,
each market TTL renewal, and each staged write. It reloads the committed
payload and preserves the invariant for the written market and all other
tracked markets. During finalization, portfolio risk refresh can fetch
prices and simulate indexes. These reads preserve market accounting
values, and Controller writeback only changes its own rows. The
invariant therefore holds in the final Controller return state. The modeled Pool
creation entry establishes that invariant from the extracted production
parameter validator and initial state. The proof reloads the actual Params
and State rows after TTL renewal, and the invariant can be reused at a
later representable ledger time. The ledger
invariant also includes the rounded supply and debt value ceiling.
The modeled `update_indexes` batch preserves it at each staged
write. Each step matches the extracted accrual loop body, keeps cash
unchanged and indexes monotone, and emits the market snapshot after any
ceiling event. Each repeat reads the previous step's committed values.
The modeled `update_params` execution accrues under the old curve, stages
the extracted parameter replacement, and validates the new curve. Its
success theorem checks that the asset identity and decimals survive,
that the Params write leaves State values unchanged, and that all
tracked markets still satisfy the invariant. The address codec must
round-trip the decoded asset identity. A failed validator after the
staged writes restores the transaction savepoint. The native regression
checks the reserve-factor contract error, while the Lean model carries
the Aeneas validator failure.

The mixed-history theorem starts with an empty set of tracked markets
and no readable Pool Params rows. Each successful Pool creation
enrolls its new market. Linked Controller Supply, Pool Borrow, Repay,
Withdraw (including liquidation mode), mixed deposit-side and debt-side
Seizure, `update_indexes`, and `update_params` derive target membership
from their successful Params reads. Each preserves the accounting
invariant and keeps every readable Params row enrolled through staged
writes and token calls. The address codec round trip rules out two
distinct markets sharing a newly created Params key. A rejected call
keeps the entire previous ledger and tracked set. Applying
`market_history_preserves_accounting` to any prefix gives the same
invariant at that transaction boundary. The timestamp lemma reuses
the stored invariant at another checked ledger timestamp, and each
subsequent call checks its own storage access and TTL effects.
Preservation through the remaining Pool entries remains open.

`public_supply_after_market_history` combines the mixed-history proof
with the next public Supply transaction. On success, the decoded request
and resolved NFT account determine the measured transfers. The Pool
owner check and ledger writes account for the minted shares, and
Controller writeback applies those same shares to positions and spoke
usage, publishes the corresponding batch, and preserves the Pool rows.
Supply returns the resolved account ID inline. On rejection the
transaction restores the ledger at entry to that Supply. This theorem
uses the linked execution model with its authorization, oracle frame
and address codec premises.

`public_supply_after_ledger_history` lets every prior invocation and
the terminal Supply use a different ledger context. It recomputes the
Aeneas millisecond clock from the new timestamp and retains the
accounting witness when Params and State reads agree. Each invocation
uses its supplied ledger sequence and TTL settings, including after a
rejected transaction. This theorem uses equivalent market reads across
the supplied contexts.

`public_supply_preserves_stored_accounting` handles a single linked
Supply under its own read footprint. The whole-ledger accounting
predicate uses a read-only view of the same store. Only successful
transaction Params and State reads let a leg use that predicate for
its accounting. Writes preserve the predicate even for markets
outside the transaction footprint. The proof carries it through
Controller admission, NFT and listing checks, token funding, Pool
settlement, and Controller writeback. The oracle frame premise now
covers the whole market ledger. The stored accounting predicate can
also transfer to a different footprint and checked clock on the same
ledger. `public_supply_after_stored_market_history` carries this
predicate through the modeled history from an empty Pool. Creation
enrolls its new market. Borrow, Repay, Withdraw, Seizure, and both
admin updates preserve the same invariant, as does each linked Supply.
Each invocation uses its own footprint, timestamp and TTL limits.
The history assumes the Pool identity and address codec stay fixed,
and oracle calls preserve the stored Pool rows. Ledger-close archival
still needs a correspondence proof.

`accepted_sdk_public_mints_from_stored_accounting` connects that
stored accounting invariant to the metered SDK Supply execution.
The successful native Params read establishes market enrollment.
The matched Params and State reads let the extracted Pool computation
use the stored invariant. Each Pool leg credits the measured receipt and
its mint drives Controller writeback. The published transaction retains
the Pool's committed Params and State values. Successful SDK decoding
and normalization establish address round trips for each funded market.
The decoder must accept only canonical encodings. Successful metered
reads establish that the exact Params and State keys of every funded
or isolation market occurred in the native footprint. Those reads also
establish the original envelope certificates from the decoded-key domain.

Soroban Lean's `build_success_layout` gives the exact
declared key set in both maps and the reached strict comparisons between
adjacent rows. `native_admission_comparison` derives a single strict
order for the mixed declared footprint. It covers account, trustline,
and contract-code keys and canonical contract data of either durability
for every Protocol 28 owner address variant. The fixed-size branches
charge `MemCmp` with declared inputs of 32, 77, and 36 bytes respectively.
Comparisons across ledger-key variants use the discriminant without a
comparison charge. Contract data compares owner, decoded ScVal, and
durability. The modeled ScVals include authorization nonces and
contract-instance markers. Comparing two nonces charges the 33-byte
`ScNonceKey` declared size. Comparing two instance markers uses only
the depth check at the ScVal layer. The SDK theorem derives the ordering
law from the canonical declared keys.

For Pool `Params` and `State`, the shared XDR proof derives the complete
key round trip from the market asset's address encoding. It checks the
variant symbol, vector, asset and hub ID map in field order, and the
remaining depth at each read. A declared native row supplies the typed
read access. Classic account and contract addresses have their own
round-trip proofs. The same key proof works at the lower depth inside a
persistent ledger entry. For a row serialized from typed fields,
`encoded_pool_entry_decodes` recovers the owner, key, payload, and
original envelope, including its modification word and V0 or V1
sponsorship extension. `projected_pool_entry_from_encoded_row` also
recovers the exact separately admitted TTL. The value codec proofs cover
every field in the Pool's typed `State` and `Params` payloads.

The public bridge uses a serialization relation between the submitted
inputs and the selected slots of the invocation's entry store.
`build_success_inputs` traces each admitted row to the input
paired with its key in read-only then read-write order. The original
entry bytes and TTL survive admission, and rent metadata stays in the
input order. When the declared keys are distinct, each submitted pair
appears in the admitted ledger. `submitted_pool_row_matches_typed`
derives the exact Pool entry, including absence, value, and TTL, from
the submitted row and its admission result. The public bridge uses this
for the deposit and isolation markets. The concrete resource reader
certifies canonical decoded footprint keys for the admission comparator.
The model initializes the Pool's persistent accounting view from the
admitted bytes and TTLs. The mint theorem uses the reached lookups to
derive the key declarations, including on warm-cache reads. The lazy
read proof records the successful decoded-key check on a cold lookup.
It compares the typed key returned by the lazy decoder with the
canonical query. Successful equality identifies the contract and key
of the original row and preserves that identity in the warm cache.
For canonical row keys, direct comparison preserves the previous result
and meter exactly. Soroban Lean's persistent header theorem
derives the exact envelope selection from the original decode.
`cold_pool_market_read_certifies_envelope` proves canonical XDR
consumption for the Params and State keys built from contract addresses
and unsigned hub IDs. Cold reads certify the original envelopes, and
warm reads reuse the certificate through Controller isolation and the
funded Pool batch. Generated accrual and Supply accounting preserve the
market identity used by the Pool write. The successful token funding
trace establishes contract addresses for the funded markets, including
every fresh market in the isolation scan. The remaining address premise
is a condition on the original Controller ledger. If the decoded account
has a singleton SupplyPositions map, its key must name a contract. The
proof follows that exact key through the Pool-only native overlay, SDK
admission, and the account read. A new NFT account has an empty opening map.
`supply_writeback_feeds_contract_position_keys` connects the committed
map to the next successful account load on the same Controller. Supply
preserves contract asset keys when its opening positions already have
them, including when the account load resolves a new NFT owner. The
same writeback establishes the singleton ledger condition for the next
Supply to that account.
The public mint theorem now runs through
`transactSdkPublicAfterStorageAdmission`. The admitted map is the map
used by the SDK. Admission's reached meter goes into the enforcing
Host's initial snapshot clone. The clone charges `MemCpy` for the
24-byte header, then `MemAlloc` and `MemCpy` for the 68-byte-per-row
buffer. It returns the same rows, including their lazy entry bytes and
TTLs. A failed charge stops before SDK entry and returns the same Host
error and reached meter with the original ledger state. A successful
clone hands its meter to the post-snapshot Host setup, whose reached
meter is used at SDK entry. The setup meters authorization collection
before decoding the entries, then charges `ValDeser` for the
HostFunction and source-account buffers in order. The authorization
reader decodes SourceAccount, Address and AddressV2 credentials and
nested contract-call trees. A successful collection proves that the
decoded entries follow the input byte buffers in order. The source
reader checks the complete Ed25519 XDR value. Install uses that source,
the decoded grants, and the invocation's nonce savepoint to build
fresh trackers. The public mint theorem uses those trackers with
`authorizeSdkClassic` for source and classic account calls. Installation
copies the 24-byte tracker-vector header, then allocates and copies the
328-byte tracker rows. A native regression exhausts CPU at the header
copy and checks that PRNG initialization is skipped. The seed must be
32 bytes before PRNG initialization, which charges two 64-byte SHA-256
iterations before dispatch. The metered HostFunction reader decodes the contract-address
`InvokeContract` arm, including the symbol, argument count, nested ScVals,
and consumption of the entire XDR buffer. Valid wire values outside
the modeled guest representation stay separate from XDR errors.
The Supply model uses the decoded Controller ID and checks the `supply`
symbol. At the reached native frame it charges for the argument vector
and each object translation, then pays the input-free
`InvokeVmFunction` charge. It projects the native relative handles
and their typed table into the SDK, and checks that those arguments
decode to the submitted ScVals. The mint theorem exposes this relation.
A later SDK failure restores the original invocation state, including
the pre-dispatch object table and nonce state.

The setup proof preserves the exact HostFunction decode or budget
error at the reached meter, before source-account decoding and SDK
dispatch. Native Protocol 28 checks compare deserialization charges and
first errors for a valid invocation with an invalid source account, a
truncated argument, nonzero symbol padding, trailing data, and a
budget failure that takes precedence over bad padding. The canonical
invocation round-trip proof applies to represented ScVals.
General correspondence to the pinned Rust XDR reader, including
protocol-specific or unrepresented variants, remains open. Other
export names, contract addresses, and HostFunction arms fall outside
this Supply endpoint model. Other authorization forms, including
delegated credentials and contract-creation trees, use a decoder
projection. The admitted footprint and slots now supply both the
initial temporary nonce view and its read/write permissions.
The root caller authorization runs the metered nonce operation over
the admitted rows when a newly selected address credential authenticates.
The flash guard receives the reached authorization meter. A rejected
nonce returns the reached error and meter with the original invocation
state. On success the authorization step projects the nonce slot and TTL
from the actual mutation receipt into the signed state used by subsequent
Supply stages. A consistency check establishes equality with the typed
authorization update. The runtime correspondence theorem proves slot
agreement from the successful native write under the ledger layout, access,
and TTL premises. Production correspondence still requires deriving
those premises from the admitted transaction and ledger settings.
`accepted_sdk_supply_nonce_matches_receipt` links the selected nonce and
TTL to the final successful SDK state and derives the exact fresh nonce row
from the admitted layout and successful metered write. Its proof follows account opening,
including Position NFT mint, the isolation scan, Pool accounting, and
Controller writeback and frame teardown. For measured SAC funding,
the two balance reads preserve the signed state, and successful
classic-account authorization cannot overwrite a present nonce. The
linked Reflector route preserves it through local configuration reads
and renewals, with the nonce frame required only of the external
provider and fallback callbacks. The enforcing signed regression also
compares the published ledger and events with SDK execution. It checks the
nonce's key, entry bytes, key hash, rent sizes and TTL after success, and
the empty ledger output after late rejection. Refinement of the actual
native ledger-change construction for arbitrary Supply remains open.
Signature verification and account lookup still use the existing typed
model. Per-tracker
conversion, native SCVal allocation, Host initialization, and remaining
VM export and fuel effects still need correspondence proofs.
The native signed and nested-entry regressions check concrete
executions. General correspondence for supported inputs and all
reached budgets remains open. The public invocation charges
`ValDeser` on the encoded resource
length and runs the Protocol 28 resource reader. It checks both vector
counts, the three resource limit words, and consumption of the entire
buffer. The reader decodes Account, Trustline, ContractData and
ContractCode keys directly, including the instance marker and nonce
key encodings. Unrepresented ledger-key or ScVal variants use the
supplied native decoder. The decoded footprint supplies both storage
maps and the read-write list for restored
indices. The restored-key set follows the submitted index order, charging
the native key clone and 24-byte map-row operations. An invalid index
returns `Storage/InternalError` at the reached meter. Resource or
restored-key failures skip the footprint build and return the original
state. The Supply prefix now uses the native LedgerKey clone model for
both restoration and the enforcing maps. It charges the 152-byte key
header once, then charges ScVal substructure only for supported
ContractData payloads. Storage-only instance and nonce keys reach the
ScVal depth check with no child data to clone. Unrepresented ScVal
encodings still use the key-clone projection. The comparator's
canonical-key premise remains separate.

The public storage prerequisite checks the persistent minimum TTL using
the Pool storage clock, which also supplies the sequence for row
admission and Pool renewals. It first constructs the
footprint, then checks `sequence + (minimum TTL - 1)` with saturating
subtraction and checked U32 addition. An overflow returns
`Context/InternalError` at the reached footprint meter, before checking
the row count, cloning the snapshot, or running the SDK. Successful
validation reuses the ordinary admission proof with the same rows and
meter. The minimum TTL is supplied from projected ledger information.
A native regression pins identical mixed-footprint bytes as the Lean
decoder check and exercises truncated resources, trailing bytes, first and
later out-of-range restored indices, and missing rows at the TTL overflow
boundary. It checks the errors, deserialization inputs, and which cases
reach the charged footprint work. The native copy tracker confirms the
152-byte header and the five 24-byte restored-map copies for the first
insertion. Exhausting CPU at the header records that single copy attempt
and returns `Budget/ExceededLimit` before map insertion. An instance
marker has the same copy charges as a fixed key. A three-byte symbol adds
one three-byte copy.

The footprint projection preserves other contracts and durabilities.
The row proof reads the original typed store at each selected key.
A successful search hit uses a reached
equality comparison. For canonical ScVals, it identifies the exact
footprint and ledger rows used by a successful native TTL read.
`pool_decoded_read_agrees_with_canonical_ledger` uses that hit to relate
the SDK's decoded value and cache update to the typed ledger without
assuming a search rank. It requires canonical admitted keys, the typed
read permission, and agreement between the admitted payload and the
typed store. Absence checks, renewals, and writes use the layout
derived from the metered build.

The public SDK rollback theorem `linked_supply_writeback_failure_restores_entry`
starts with the original SDK words and follows successful funding and the
Pool child call. It passes the decoded mutation vector to the Controller
finalizer. If finalization rejects it, the public transaction returns that
exact error and restores the entire entry state, including token balances,
Controller and Pool storage, TTLs, events, and the authorization state.
An accepted prefix of merge legs cannot mask a later usage error. The
extracted spoke-cap check supplies contract error 311 when its numerical
premises hold. The native signed regression checks that both the NFT mint
and the Pool batch event occurred in the failed call, that neither was
committed, and that retrying with the same nonce succeeds at the cap.
The generic SDK return encoder can exhaust a full object table when
given a large ID. The linked resolver proves that every successful
Supply ID fits the Position NFT's 32-bit token ID. New accounts widen
the minted token ID and existing accounts pass the same bound during
ownership resolution. Consequently every reached Supply return is an
inline U64 with no object allocation, even with a full table.

`runSdkPublicWithIsolation` connects the original SDK words to the same
metered isolation and Pool engine as the typed Native Controller entry.
It authorizes the original payment vector, resolves or creates the
account, and threads the reached isolation meter and decoded market
cache into funding and the Pool child. The metered entry
`transactSdkPublicWithFlagReads` also carries the meter through both
session flag reads. Given agreement between successful flag reads and
the corresponding SDK ledger reads,
`accepted_sdk_public_uses_measured_receipts` links the decoded request
and its admission meter to measured receipts, the matching Pool mutations,
Controller writeback, and the encoded account ID.
The flag agreement lemmas reduce these premises to the guest-memory
symbol for `Paused`, the initialized instance lookup projection, and
the native temporary ledger projection and value conversion for
`FlashLoanOngoing`. The latter reuses the Pool's ordered ledger lookup
proof to identify the native row that supplies the Bool. The presence
and value lookups now derive their results from the same projected
temporary slot, including an explicit empty row. A true flag returns
the flash-loan contract error after authorization. A converted non-Bool
traps at the SDK boundary, restoring the entry state while keeping the
reached meter.
The native presence lookup supplies the footprint hit. Given the
footprint projection, the metered search determines its access bit
and rules out hits for undeclared keys. Lean derives typed read
permission from that hit.
The temporary value reader uses the shared contract-data XDR decoder
with the temporary durability tag. A successful read obtains its value
from the admitted decoded cache or from cold XDR decoding and metered key
verification. A projected Boolean converts inline and leaves the meter
at the point reached by the row read.
The source-pinned flash session setter establishes the Boolean slot
invariant by writing true or removing the entry. Given the footprint,
row and payload projections, the native value reader discharges the
flash flag agreement premise of the public Supply theorem.
The guard body starts with the flag active. A successful outer exit
clears the flag, and a nested exit preserves it when the callback keeps
the active window intact. Guard errors restore the entry savepoint.
Within an active window, a public Supply with successful authorization
and a successful projected flag read returns error `400` at the
reached meter.
After a successful outer close, the flag read yields false under the
same projection. The SDK continuation then aggregates the original
payments and runs the existing account-resolution and accounting
pipeline from the reached meter. The post-close ledger is the savepoint
for this separate invocation. The native regression executes Supply
after a repaid flash loan and checks the exact increase in Pool cash.
For `Paused`, successful cold initialization uses exactly the decoded
source rows and validates their order. Warm initialization keeps the
admitted cache. Given the source or cache projection and the comparator's
value semantics, binary search derives the exact lookup result. In
particular, a key absent from the source cannot yield a hit.
`metered_sdk_writeback_failure_reverts_funded_pool` restores entry state
after a late Controller writeback error and keeps the meter reached by
the successful Pool call. On failure
`transactSdkPublicWithIsolation` restores the entry ledger, including
signed authorization state, and returns the reached meter.
`sdk_public_returns_inline_after_execution` proves that the return
preserves the object table and the reached meter in this model.
SDK admission and the native return path still require general
Host correspondence.

The pause and flash-loan flag models follow SDK storage access order.
The `Paused` adapter models the SDK tuple constructor at the Host
boundary. Given the packed symbol in the projected guest memory, it
derives the exact singleton vector after the container charges, range
check, copy, element validation, and Host allocation. A failure during
construction skips the entire storage read and authorization, restores
the entry ledger, and keeps the reached meter. On success both storage
calls reuse the constructed key.
The presence check can fail or report absence before any value read.
When present, the value is read and converted to Bool. A malformed
value reaches the SDK's optimized unwrap trap. The pause read precedes
authorization, and the flash-loan read follows authorization and
precedes payment validation. The compiled Controller regression checks
both malformed flags and transaction rollback. The extracted native
presence proofs cover failure while initializing instance storage,
and temporary-key allocation, footprint and ledger searches for a
projected native context. A present temporary flag reaches a second key
allocation and the get lookup. Lean connects a failure at either step
to the public SDK savepoint and preserves the reached meter. The
temporary read takes checked views of the native arrays and a Host
value-conversion callback.

The pause model charges the cold instance map's collection in Host order
before converting each key and value. The conversion model covers the
stored Bool and the singleton vector with the short `Paused` symbol.
It checks recursion depth, reserves the vector before converting its
element, and charges the Host object after handle admission. A Bool
requires no allocation. The model preserves budget errors and maps other
conversion errors to `Value/InternalError`, as the Host does for ledger
values. A first-key conversion failure restores the entry ledger with
the reached meter before authorization. After successful conversion,
the model charges the 24-byte-per-entry construction scan and compares
adjacent keys. It reuses the warmed map for the second lookup.
When both lookups succeed and the projected map has an ordered slot for
the flag, both select that same slot. A stored Bool supplies the pause
value, and a malformed value traps. The absence path skips the second
lookup. The public SDK savepoint restores entry state on a pause read
failure before authorization. Native frame, guest-memory and object-table
correspondence are still required, including return-handle translation.
For distinct canonical singleton enum keys, the model compares the probe
to the search key and charges argument integrity, both vector visits, the vector copy and
comparison, and any long-symbol visits and byte comparison. The proof
connects successful comparisons to decoded key order. On a cold frame,
successful adjacent-key validation establishes the strict order used by
binary search. On a warm frame, the proof uses the cached map's order
invariant. Both paths derive the public `Paused` result before
authorization when the stored flag is true and the two reads succeed.
Other ScVal shapes use callbacks. Native key handle identity, the
comparator, and the frame used by the extracted value lookup still
need end-to-end correspondence.

The native recorder also traces the public signed Controller fixture. Pass
the release artifact directory used by the linked tests, and run Lean on
the resulting trace using the same replay command as for Pool Supply.
Recapture older traces to include frame allocation and ownership records.

```sh
python3 verification/aeneas/integration/trace-native-supply.py \
  --host-crate /path/to/soroban-env-host-28.0.2.crate \
  --linked-controller-wasm-dir /path/to/linked-release-artifacts \
  --output /tmp/native-linked-controller-supply.trace
```

Add `--pool-owner-auth` to keep just the direct invoker authorization
charges from the accepted and late-rejected signed Controller calls.

The replay reconstructs the Controller and token transfer authorization
tree, verifies the signature against the native digest, and checks reuse
of that grant without a second nonce write. It obtains the Pool input from
the two observed token balances around the transfer and checks the Pool
write and snapshot against the extracted accounting. On acceptance it
also checks the returned account ID and full Controller batch payload.
The recorder captures raw persistent ledger rows before and after both
the successful call and the cap rejection. The replay uses the native listing and initial spoke
usage to run the extracted position and spoke calculations, then checks
the committed Controller metadata, position, and usage values and TTLs
against the Soroban Lean writeback. It checks the NFT owner and the Pool
market rows the same way. The Aeneas spoke check gives code 311 for the
rejected Pool mutation at the cap read from that invocation's original
ledger. The replay compares the rejected before and after rows and TTLs.
The native fixture checks full ledger equality and absence of committed
events on both failures, and the replay checks nonce rollback.

The linked Controller replay also uses the captured signature and
invocation with the metered root authorization model. A unit CPU cost
per nonce charge isolates that path. The check compares the nonce TTL
to the captured native write, rejects the original empty row as a write
receipt, and forces the first nonce charge to fail under a zero CPU budget. The native trace's resolved schedule and
VM refunds are replayed separately.

For a CPU exhaustion trace, add `--linked-controller-cpu-limit` with a
limit calibrated for the release artifacts. The replay requires the
normal budget failure to occur after a successful Pool return, compares
the staged Pool write with the contract-error run, and checks the
unwind refunds from the popped frames' allocation costs and nonce rollback.
When the failing charge returns directly from a Controller import, the
replay also checks its entry settlement, zero refill and zero exit fuel.
For this fixture the temporary Host
probe gives diagnostic shadow work an unlimited budget so that trace
rendering can finish under a normal CPU cap. The replay still checks the
resolved costs and counters on both normal and shadow lanes. This is
concrete trace evidence for the fixture. General derivation of the linked
charge schedule from the source and ledger remains open.

Correspondence for general SDK inputs, custom-account authorization,
and per-charge Host effects remains open. The token theorems use Stellar
Asset Contract semantics. The separate fee-on-transfer test exercises
measured receipt behavior for another token implementation.

Build the Pool bridge as above, add
`lake build ControllerAeneas.Proofs.SpokeUsage PositionNftModel.InvariantProofs OracleAeneas`
to the lending build, and check these modules using the same `LEAN_PATH` and
audit directory.

```sh
lean -DwarningAsError=true -R ../integration -o "$audit_dir/ControllerSupplyHost.olean" \
  ../integration/ControllerSupplyHost.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/ControllerSupplyMarkets.olean" \
  ../integration/ControllerSupplyMarkets.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/ControllerSupplyCreation.olean" \
  ../integration/ControllerSupplyCreation.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/SupplyPriceAggregator.olean" \
  ../integration/SupplyPriceAggregator.lean
lean -DwarningAsError=true -R ../integration -o "$audit_dir/ControllerSupplySdk.olean" \
  ../integration/ControllerSupplySdk.lean
lean -DwarningAsError=true --stdin <<'LEAN'
import Audit
import ControllerSupplySdk
#assert_standard_axioms ControllerSupplyHost
#assert_standard_axioms ControllerSupplyMarkets
#assert_standard_axioms ControllerSupplyCreation
#assert_standard_axioms SupplyPriceAggregator
#assert_standard_axioms ControllerSupplySdk
LEAN
```

Pool Borrow uses the same typed ledger and SDK batch encoding. The
`borrow_commits_paid_mutations` theorem exposes each accounting write
and token payment in order. `staged_borrow_matches_accounting` proves
the debt mint is the mathematical ceiling, that position and market
debt increase by the same shares, and that cash falls by the amount
sent. The shared Soroban Lean transfer-frame theorem lets
`borrow_preserves_supply_invariants` carry the invariant through the
token transfer for all tracked markets. This route uses Stellar Asset
Contract semantics. Other token implementations and arbitrary native
Host metering remain outside this correspondence.

Pool Repay shares the owner-authorized mutation batch entry with Borrow.
It decodes bare SDK actions and stages the market write before calling the
asset contract to refund any overpayment. The Aeneas accounting witness
proves that the full-close amount rounds up, partial debt-share burns round
down, and the booked cash plus the refund equals the offered amount. The
staged write preserves the market value ceiling and the refund preserves
the Pool rows. A failed refund restores the modeled ledger before any
later action is decoded. The model takes the offered amount from the
owner-authorized action. The Controller-side proof must derive it from a
funded receipt. Native Repay error-code and charge correspondence remain
open.

The native linked tests use release-style artifacts (the pinned stack size
and stripped spec documentation in `scripts/build_e2e_wasm.sh`). Point
`LENDING_PROOF_WASM_DIR` at a directory containing freshly built Controller,
Pool, Position NFT, Price Aggregator and mock oracle artifacts, then run:

```sh
cargo test --locked -p test-harness --test supply_linked_wasm \
  --test supply_authorization_linked_wasm --test supply_ed25519_metered \
  -- --include-ignored --test-threads=1
```

The remaining Supply work includes provider execution and aggregator
configurations with other providers, mixed-provider pairs and recursive prices. General
correspondence for the modeled transaction, including SDK decoding,
authorization effects and per-charge failure ordering, remains to be proved.
The next endpoint can reuse
the receipt and transaction boundary, the Pool accounting proofs, and
the Controller storage and event patterns.
