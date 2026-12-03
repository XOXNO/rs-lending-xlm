# Extraction crates, trusted models and Aeneas workarounds

This document describes how the controller and pool proofs get their Lean
code. The theorems are in [controller.md](controller.md) and
[pool.md](pool.md). Pinned tool versions and shared trust assumptions
(faithful translation, panic = abort) are in
[../README.md](../README.md#trusted-base). Neither library copies the
rounding specifications (`Spec`, `FloorCeilSpec`, `HalfUpSpec`). Both import
them from `lean/FixedPoint/`.

## Controller

### Controller extraction crate

`verification/aeneas/controller/` is a standalone Cargo workspace
(`[workspace]` table, members `.` and `shim`). It is outside the root
workspace and every Wasm build.

**Included verbatim** through `#[path]`:

* `common/src/constants/` (`src/constants.rs`) and
  `contracts/controller/src/constants.rs`, re-exported together so both
  `common::constants::X` and `crate::constants::BAD_DEBT_USD_THRESHOLD`
  resolve.
* `common/src/math/{fp,fp_core}.rs` (`src/math.rs`). `fp_core` stays private,
  as in `common/src/math/mod.rs`, so controller files reach it only through
  the typed `fp` wrappers.
* `common/src/rates/{scaling,value}.rs` (`src/rates.rs`, with the `pub use`
  lines of `rates/mod.rs`). The crate does not need `curve`, `index`,
  `compound` and `simulate`.
* `contracts/controller/src/positions/liquidation/{curve,math,plan,apply}.rs`
  (`src/positions/liquidation/mod.rs`).
* `positions::withdraw_entry` extracts the typed Withdraw route and checked
  payout zip. Post-Pool solvency is generated after a typed LTV-restamp
  boundary. The Pool settlement and Controller merge remain a typed boundary.
  The payout loop spells out the existing checked zip because Aeneas does
  not return the mutable payout vector captured by the generic closure.
* The typed Supply entry in `contracts/controller/src/positions/supply_entry.rs`,
  its shared caller and flash guard in `risk/validation/entry_auth.rs`, and the
  common position finalizer in `positions/finalize.rs`. The real Controller
  SDK entry calls the same typed function after decoding. The extraction
  uses the same pinned `#[when_not_paused]` macro, with a typed pause check
  supplied at the Host boundary.
* `market_entry` mirrors the typed Claim Revenue and Update Indexes wrappers
  with the same Stellar pause macro and production dispatch. Parity checks the
  attribute as well as the wrapper text. Native pause-state reads are external.
* `contracts/controller/src/positions/supply_deposit.rs`. The extracted
  deposit assembles the Pool batch from the ordered inputs, checks for new
  assets requiring prices, calls the Pool, and sends the same rows and
  mutations to the merge. The extracted entry gate runs the position-limit
  and whole-unit isolation checks before scanning the normalized markets.
  The shared generated counter uses the configured instance limit and counts
  distinct requested markets absent from the supply or debt map. A top-up
  bypasses the limit comparison even when governance has lowered the limit.
  Each generated market check reads the hub, rejects a deprecated spoke
  before reading its listing, and checks listing halt status before collateral
  permission. The registry reads, halt observation, price fetch, token transfer,
  and Pool call remain typed effects. The extracted receipt constructor
  takes the observed amount, the market, and the account's old shares.
  The merge checks response length before touching a leg, zips the entries
  and results, refreshes risk, and uses the returned shares and index in
  accounting. Spoke usage and event buffering cross typed Host boundaries.
* `contracts/controller/src/risk/supply_refresh.rs` contains the production
  refresh and hypothetical health check. Extraction includes the short-circuit
  decision, hypothetical position update, and the existing risk totals. Price
  and index loading retain their existing effect boundaries.
* `contracts/controller/src/spoke_usage.rs` (`src/lib.rs`). The
  `enforce_spoke_cap` root takes a usage row and the already computed position
  delta. Its extracted dependencies compute the cap, select the counter,
  check the addition and compare the two scaled values.
* `contracts/controller/src/risk/position_params.rs` (`src/risk/mod.rs`).
  Production and the extracted program share the liquidation-tuple comparison,
  the minimum health-factor check, and the LTV and liquidation-field updates.
  The linked Supply model supplies the hypothetical portfolio and runs the
  extracted risk totals for the health check.

**Generated from production.** `controller/gen_totals.py` (run by
`extract.sh`) copies `contracts/controller/src/risk/totals.rs` to
`src/risk/totals.rs`. It replaces the `fn(&Env, Ray, Ray, Wad) -> Wad`
argument of `sum_debt_usd_loaded` with an enum `DebtValue { HalfUp, Ceil }`.
The `apply` method of the enum calls exactly `position_value` and
`position_value_ceil`, the two functions production passes. Aeneas cannot
translate higher-ranked `fn` pointers ([issue 2](#controller-aeneas-issues)).
Each of the four
substitutions must match exactly once, so a production edit there fails the
extraction.

`src/lib.rs` declares `extern crate self as common;` so `common::...` paths
resolve to this crate.

**Stand-ins**, each never extracted or a field-for-field copy:

* `src/types.rs`: `SpokeConfig`, `SpokeAssetConfig`, `SpokeUsageRaw`,
  `HubAssetKey` (derives `PartialEq, Eq` as in
  production), `PriceFeed(Raw)`, `MarketIndex(Raw)`, `AccountPosition(Raw)`,
  `DebtPosition(Raw)`, `PaymentTuple`, `SeizeEntry`, `RepayEntry`,
  `LiquidationResult`, `Account` without `mode`, all with production fields
  and verbatim `From` conversions (production's `#[contracttype]` only adds
  XDR serialisation). Also `AccountPositionType`, `AggregatedPayments`,
  `ScaledPositionRaw` (two `From` impls), `PoolAction`, `PoolWithdrawEntry`,
  `PoolSeizeEntry`, `AssetConfig`, `Account::get_or_create_supply_position`
  (verbatim) and a field-less `PoolPositionMutation`.
* `src/errors.rs`: the raised variants with production codes. Codes are not
  modelled, and every `panic_with_error!` aborts.
* `src/validation.rs`: `expect_invariant`, `require_positive_amount`,
  `require_non_empty_payments`, verbatim.
* `src/payment_legs.rs` (re-exported as `crate::payments`):
  `aggregate_positive_payments` and `aggregate_payment_amount`, verbatim from
  `contracts/controller/src/payments.rs`. `transfer_amount_measured` is opaque.
* `src/context.rs`: the [Context model](#controller-trusted-base);
  `spoke_config` is opaque.
* `src/storage.rs`: `iter_typed_positions` and `iter_debt_positions`.
  Production's `map.iter().map(|(k, raw)| (k, From::from(&raw)))` becomes a
  loop that pushes the same items in order and returns the vector's iterator
  (Aeneas translates neither `impl Iterator` returns nor `map`).
  The spoke usage storage signatures let the full Rust module compile.
  The extracted arithmetic root receives its row as an argument.
* `contracts/controller/src/account/supply_position.rs` is included verbatim.
  The supply row conversion and both position updates are extracted. The
  shim supplies marker traits for the SDK map bounds and Lean models the
  map's set and remove operations.
* `contracts/controller/src/positions/debt_settlement.rs` is included
  verbatim. It translates repayment result pairing, the result count check,
  the debt merge, and the index cache update. The Pool child call and the
  debt event buffer remain external to the extracted model.
* The ordinary `process_repay` and `settle_repay` bodies are mirrored from
  production with stand-in parity checks. The generated funding loop preserves
  payment order and uses the amount observed at the Pool. The generated merge
  uses the production `Repay` action tag. Account metadata, Position NFT
  ownership, debt storage, and token observations are typed boundaries.
* `risk::validation` copies the post-Pool risk gate and whole-unit floor
  from production, and stand-in parity checks both bodies. The production
  Certora hook is a no-op in this build. The configured or default instance
  floor remains a typed storage-read boundary.
* `router_input::remaining_router_input` includes the production helper
  from `strategies/swap/settlement.rs` verbatim. The reached router route
  calls it after the post-router input balance read and before the refund
  decision or output read. The helper keeps both signed subtractions and
  checks input increase before computing or checking spend.
* `markets::claim_revenue` and its per-market handler are copied verbatim.
  Accumulator storage, the Pool call, transfer and event publication remain
  typed effects. The token read before the Pool claim and the read in
  `balance_delta_since` afterwards are separate observations. The latter
  uses the signed checked subtraction from the production body.
* `positions::enforce_spoke_asset_flags` is copied verbatim. It translates
  the pause, freeze and seizure assertions from the cached typed listing.
* Opaque (signatures only, Charon `--opaque`, meaning in
  `FunsExternal.lean`):
  * `account_store.rs` (re-exported as `crate::account`):
    `cleanup_account_if_empty`.
  * `external/{mod,pool}.rs`: `fetch_market_index`, `pool_seize_positions_call`,
    `pool_repay_call`.
  * `positions/mod.rs`: `apply_withdraw_batch`.
    The outcome conversion, position reads and usage dispatch are copied verbatim.
  * `context.rs`: the cached spoke asset lookup and stored Pool sync response.
    The latter keeps the asset-decimals field used by whole-unit isolation.
  * `storage/protocol.rs`: the instance position-limit read.
  * `positions/liquidation/bad_debt.rs`: `execute_bad_debt_cleanup`.
* Never extracted (signatures for compilation): `collections.rs`
  (`push_unique_address`, verbatim), `events.rs`.

`../check_standins.py`, run first by `run.sh`, compares the copied items in
`controller/src` (`types.rs`, `cached_price`, payment aggregation,
`make_pool_action` and others) with production. An adapted or opaque stand-in
(`cached_market_index`, `load_markets`, `spoke_config` and others) pins the
hash of the item it replaces.

**Scripts.** `controller/extract.sh` lists the roots (`--start-from`) and
opaque items (`--opaque`) and passes `--inline-anon-consts`
([issue 1](#controller-aeneas-issues)). `controller/postextract.sh` applies
one fix to `Funs.lean` ([issue 3](#controller-aeneas-issues)). `run.sh` sets a
fresh Cargo target and redirects extraction to scratch. For direct runs of
`extract.sh`, `AENEAS_LLBC_DEST` sets the LLBC output path,
`AENEAS_LEAN_DEST` sets the Lean output directory, and `KEEP_TEMPLATES=1`
keeps `*_Template.lean`.

**Shim** (`controller/shim/`, package `aeneas-soroban-shim`, extended from
`verification/aeneas/shim`): `Env`, `I256`, `Error`, `panic_with_error!` as
in the rates crate, plus `assert_with_error!`, `Address`, `Vec<T>` (with
`VecIter<T>`, `IntoIterator`) and `Map<K, V>`. Charon translates only shim
signatures. Their meaning is in the trusted base.

### Controller trusted base

Beyond the [shared assumptions](../README.md#trusted-base), the proofs trust
the models in `lean/ControllerAeneas/TypesExternal.lean` and
`FunsExternal.lean`:

Supply's generated entry calls the modeled authorization, temporary flash
read, account resolution and deposit effects. Its finalizer calls the
spoke-usage write, supply-map write, account TTL renewal and position event
effect in order, and returns the resolved account ID only after they succeed.
`SupplyEntry.lean` proves that sequence and its early guards through the
generated code. `SupplyDeposit.lean` proves the ordered funding loop and the
exact Pool entry constructor. `ControllerSupplyHost.lean` feeds the constructor
the receipts derived from Soroban token balance reads and proves equality of
the old shares with the successfully decoded account for present and missing
  markets. `SupplyMergeBatch.lean` checks the result length, ordered merge and
  first failing leg. `SupplyMerge.lean` proves that successful distinct-market
  batches leave each Controller share balance equal to its paired Pool
  result. The ordered SDK position-map proof agrees with the extracted raw
  row when both effects use the same refreshed position. For indebted accounts, the
  Soroban loader preserves cached keys and supplies the price and index for
  every requested market. The extracted loader leaves that filled cache
  unchanged. When valuation stays within its arithmetic domain, changing
  the order of supply or debt rows preserves the health decision.
  `decoded_supply_put_permuted` derives the hypothetical portfolio from the
  decoded ledger account. Replacing a position preserves its order, and
  inserting one changes only its order relative to the extracted map.
  `decoded_hypothetical_supply_health_agrees` uses that result for the 1.05
  gate. It compares price and index lookups and allows each loader to return
  its own ordered cache. Warm-cache reads leave the ledger unchanged. On a
  cold load, `loaded_supply_risk_market_lookups` traces each new value to the
  decoded configured Oracle or Pool reply. The Controller extraction
  environment carries typed replies for a single execution.
  `sourceMarketReplay` keeps the incoming cache rows and fills that
  environment from the successful Soroban load.
  `source_risk_market_load_replays_linked` proves that the generated
  source load starts from those incoming rows and recovers the observed
  values for every requested key. The 1.05 bridge still uses the
  portfolio arithmetic domain.
  `decoded_supply_risk_refresh_agrees` reuses that decision after inserting
  the returned Pool index. It derives the old position from the decoded
  ledger account and proves agreement on the entire refreshed record,
  including the path that skips the health gate.
  `supply_merge_records_source_risk_row` matches the nonzero map row and the
  risk record buffered for the event to the source result.
  `supply_writeback_preserves_merged_row` carries that row through
  later distinct-market merges into the durable map, and retains the
  risk record in the final event buffer.
  `supply_batch_event_records_merged_risk` identifies the emitted delta at
  the funded entry's batch offset. The finalizer theorem derives the
  merge position, ordering, and event offset from the same successful
  writeback. `public_supply_batch_records_source_risk` applies it to the
  resolved account and concrete linked loader of a successful public
  Supply, and relates the row and event to the paired Pool mint and
  the returned account ID. It
  requires decoding the resolved account at batch entry and arithmetic
  bounds for the specific portfolio evaluated if the health gate runs.
  `supply_merge_steps_preserve_account_decode` supplies the reached decode
  from the initial one and preserves the typed owner, spoke, and debt
  rows. The writeback retains that typed account interpretation in its
  committed supply map. A newly minted account starts with empty position
  maps and decodes once its caller address is recognized by the codec.
  `sdk_supply_existing_resolution_follows_writeback` recovers the committed
  supply and debt portfolios on the next successful SDK admission and
  resolution of the same account, using its current NFT owner and spoke.
  Authorization must preserve contract-data storage. The debt value
  survives finalization if the linked risk loader preserves that slot.
  The linked Pool index reads preserve it, while the price callback is
  required to preserve it at its interface. Production correspondence
  for public cross-contract effects and exact failure paths remains open.
  `linked_supply_listing_step` relates a successful modeled SDK read of a
  listing to the generated permission check using the same decoded fields. It
  retains the exact pause, freeze and collateral-permission errors on the SDK
  side. Aeneas's halt observation treats pause and freeze as one rejection.
  `supply_listing_failure_precedes_prices` carries a reached listing rejection
  into the market result before the price callback. The linked SDK restores
  the transaction entry state on that market rejection for both an existing
  account and an account whose NFT mint has already been staged.
  `source_supply_limit_matches_preparation` connects the generated Supply
  counter to the typed account decoded from the same ordered ledger map.
  For normalized rows and matching observations of a successful limit read,
  the model and extraction agree on the new-slot count and outcome.
  The SDK distinguishes checked-add overflow (33) from a limit rejection
  (109) and returns either error before isolation or pricing.
  For normalized rows, `source_isolation_plan_matches_preparation` derives the
  generated read order and the sum of the vector lengths from successful
  ledger preparation. A top-up or sole resulting position skips the scan.
  Otherwise it scans new markets in payment order and appends the sole
  existing market when present. The linked isolation proofs replay successful
  Pool observations into the extracted guard and preserve error 109 for a
  reached low-decimal market before listing, pricing or funding. The successful
  metered replay proves address round trips for exactly the selected keys from
  SDK payment admission and the decoded ledger account. It assumes every
  address the decoder accepts is the canonical encoding of the returned ID.
  The signed SDK rejection theorem uses the same successful scan prefix to
  prove the generated assertion failure and restores the invocation
  savepoint with the meter reached after the rejecting Pool load.
  `IsolationReadAdapter` assumes agreement with that specific native
  load and a cache relation for successful market checks.

* **`I256`**: exact integers with the host's 256-bit traps.
* **Rust core**: `LendingAeneas.CoreModels` defines the checked power,
  absolute difference, lossless `u32` widening, and Option operations used
  by the extracted code.
* **`Address`**: opaque handle (`Nat`). `clone` is identity. Equality is
  equality of handles.
* **`Vec<T>`**: Lean `List T`, index 0 first.
  * `Vec::new` = `[]`. `push_back v x` = `v ++ [x]`.
  * `Vec::iter` yields front to back. `VecIter T` is the not-yet-yielded
    list. `next` pops the head and returns `None` when empty.
  * `clone` returns the same elements (soroban-sdk `Vec` is a host object
    with value semantics: `clone` copies the handle, mutations rebind).
  * `len` (as `u32`), `is_empty`, `get(i)` (`None` out of range), `set(i, x)`
    (traps out of range), `remove(i)` (shifts later elements down, with `None`
    and an unchanged list out of range), `append`, `into_iter` (front to back).
  * Not modelled: the host's `u32::MAX` length limit. `push_back` never
    fails. The only theorem that pushes builds an output no longer than its
    input.
* **Map model** (`Map<K, V>`): Lean `List (K × V)` in iteration order.
  * `get k` returns the value of the first entry with key `k` (compared by
    value, decided classically). `set k v` replaces it or appends `(k, v)`.
    `keys`, `iter`, `len` and `is_empty` read the list.
  * Proofs rely only on `get` after the list is given and on `iter` and `keys`
    that yield the list.
  * Not modelled: the host's ascending key order and key uniqueness.
    Theorems quantify over all entry lists, so they cover sorted, unique
    ones.
* **Rust core**, per the Rust docs: `i128::saturating_mul` (exact product
  clamped to `i128`), `Option::map_or`, `Iterator::{all, find}` (front to
  back, with a stop at the first `false` or match).
* **Context model** (`src/context.rs`): the two caches the extracted code
  reads, `token_prices` (`Map<Address, PriceFeedRaw>`) and `market_indexes`
  (`Map<HubAssetKey, MarketIndexRaw>`).
  * `cached_price`: production body. It aborts when the asset is uncached.
  * `cached_market_index`: production body, with the one-key pool fetch as one
    call.
  * `oraclePrice` and `poolIndex` decode the typed Controller environment
    inputs. An absent price aborts the modeled source load.
  * Uninterpreted Lean constants (`opaque` definitions, not axioms) stand for
    the rest of the host state, so theorems hold for every value:
    `poolAddress`,
    `spokeConfigOf`, `fullSpokeAssetConfig`, `spokeExitOk`,
    `transferReceived` (measured balance change, for any token behaviour).
  * `load_markets` caches each key's missing asset price (it aborts if the
    oracle has none) and missing index, and it keeps cached entries.
    Production batches the same fetches.
  * `cached_pool_address`, `spoke_config`, `require_spoke_asset`,
    `apply_spoke_exit`, `record_supply_position_update`: these project out
    spoke usage, configuration caches, event buffers and the pool-address cache.
  * `cached_spoke_asset` models a successful read of the full typed listing
    without cache or metering effects. The risk fields and flag decisions refer
    to the same observation. Aeneas retains the order of the flag assertions
    and abstracts the selected Soroban error as an assertion failure.
  * `spoke_config` returns `spokeConfigOf spoke`, and aborts when it is
    `None`. That happens when the spoke does not exist or the context is bound
    to another spoke.
  * `transfer_amount_measured` aborts unless `amount > 0` and returns
    `transferReceived`.
  * `pool_repay_call`, `apply_withdraw_batch`, `pool_seize_positions_call`,
    `cleanup_account_if_empty`,
    `execute_bad_debt_cleanup`: uninterpreted. A
    caller's theorem either ignores them or states the call as an equation.

### Controller copied proofs

Each extraction has its own copy of the common math, so its proofs exist
once per library.

* `Host`, `MulDiv` (`mul_div_floor_spec`), `FloorCeilRescale`
  (`rescale_floor` and `rescale_ceil`), `HalfUp` (`mul_div_half_up_spec`),
  `HalfUpDivInt` (`div_by_int_half_up`): the RatesAeneas files with library,
  crate and shim names changed, written by `../sync_copies.py`. `run.sh`
  fails if one is stale.
* `FloorCeilCore` (`mul_div_ceil_spec`): hand-adapted, without the
  unextracted `mul_div_floor_saturating` section. That section is
  `Saturating.lean` (copied from `RatesAeneas/Proofs/FloorCeilCore.lean`,
  per its header).
* `Scaling.lean`: `RatesAeneas/Proofs/FloorCeilScaling.lean` up to
  `unscale_borrow_ceil_spec`, without `calculate_scaled_*`. It renames
  `unscale_supply_floor_spec` to `unscale_supply_floor_isFloor` because
  `Seizure.lean` has its own.

### Controller rebuild

```sh
export AENEAS_HOME=/path/to/aeneas-nightly-2026.11.12-0d21a9e   # or your unpacked release
export PATH=$HOME/.elan/bin:$PATH
cd verification/aeneas
ALLOW_DRIFT=1 ./run.sh controller   # extract.sh, then postextract.sh, then lake build ControllerAeneas
```

`extract.sh`:

1. Runs `gen_totals.py`. In the default `run.sh` check it uses `--check` to
   verify the tracked stand-in without writing it.
2. Runs `charon cargo --preset=aeneas --inline-anon-consts --dest-file
   <llbc-path> --start-from ... --opaque ... -- --locked`.
3. Runs `aeneas -backend lean -dest ../lean -subdir ControllerAeneas
   -split-files target/llbc/controller.llbc` (`-subdir` makes imports
   `ControllerAeneas.*`).
4. Deletes `*_Template.lean`.

`run.sh` then runs `postextract.sh` ([issue 3](#controller-aeneas-issues)) and
qualifies the generated discriminant instances.

### Shared Lean imports

The pinned Aeneas backend elaborates discriminant instances with anonymous
names derived from the enum's basename. Controller and Pool can therefore
compile separately and still collide when one proof imports both. The
`qualify_discriminants.py` postprocessor switches generated enum attributes
to `LendingAeneas.Discriminant`. That attribute reuses Aeneas's match and
instance generators and supplies the enum-qualified name. It preserves all
constructor values and scalar types. `LendingAeneas.CoreModels` provides
the common Rust core definitions at the names expected by the extraction.
The default run builds `CombinedAeneas` to check simultaneous Controller and
Pool imports and their error encodings.

### Controller Aeneas issues

1. **Internal error on `process_excess_payment`** (`InterpAbs.ml` line 940,
   reported as `Interp.ml` line 686). The trigger is a short-circuiting loop
   condition that compares a derived-`PartialOrd` newtype against a
   temporary. Here is a minimal reproduction:

   ```rust
   #[derive(Clone, Copy, PartialEq, PartialOrd)]
   pub struct W9(i128);
   pub fn v9(excess: W9, mut n: u32) -> W9 {
       let mut rem = excess;
       while rem > W9(0) && n > 0 {   // `rem > W9(0)` alone, or `rem > z` with a local `z`, works
           n -= 1;
           rem = W9(rem.0 - 1);
       }
       rem
   }
   ```

   Production's condition is `remaining_excess_usd > Wad::ZERO &&
   current_index > 0`. Charon's `--inline-anon-consts` avoids the error
   (`--no-code-duplication` does too, but it breaks other functions).
   The original `Funs.lean` comparison showed the other translations were
   unchanged. Charon's help warns that the option is unsound for promoted
   constants used with a `'static` lifetime. Review that assumption when
   expanding the Controller extraction roots.
2. **Higher-ranked `fn` pointers are unsupported** ("arrow types with locally
   quantified regions"), and so is coercing a function item to one.
   `gen_totals.py` avoids the problem
   ([crate section](#controller-extraction-crate)). A generic
   `F: Fn(&Env, ..)` for `position_value` also fails ("lifetime constraint
   relating a higher-ranked lifetime to a free lifetime").
3. **Provided `Iterator` methods emitted as instance fields.** For the shim's
   `impl Iterator for VecIter<T>`, Aeneas puts `all`, `find`, and `zip` in the trait
   instance. The Lean library's `Iterator` has no such fields (Aeneas warns),
   so `Funs.lean` does not compile. Calls go to
   the Lean iterator default functions directly, so
   `controller/postextract.sh` deletes exactly those fields from that one
   instance, and it fails on any other shape.
4. **Parameter names shadow module namespaces.** A function with parameter
   `account` (or `payments`) calling `crate::account::f` is emitted as
   `account.f`, which Lean reads as field access. The crate defines those
   items in `account_store` / `payment_legs`, re-exported as `crate::account`
   / `crate::payments`, so generated names differ from the parameters.
5. **Closures with a mutable capture.** The repayment coverage check
   uses an explicit short-circuiting loop so Aeneas can extract the
   mutable cache without a handwritten closure model.

## Pool

### Pool extraction crate

`verification/aeneas/pool/` is a standalone Cargo workspace (own
`[workspace]` table). It is outside the root workspace and every Wasm build.

| Path | Contents |
|---|---|
| `pool/Cargo.toml` | Package `pool-aeneas`. `soroban-sdk` renamed to the shim. `[package.metadata.charon]` lists the roots |
| `pool/src/lib.rs` | Crate root. `#[path]` includes. `extern crate self as common` |
| `pool/src/{types,oracle,ownable,storage,time,events}.rs` | [Stand-ins](#pool-stand-ins-and-shim) |
| `pool/shim/` | `aeneas-pool-shim`: signature-only `soroban-sdk` stand-in (extended from `../shim`) |
| `pool/shim-macros/` | `aeneas-pool-shim-macros`: identity `#[contracttype]` / `#[contracterror]` |

**Included verbatim** (`#[path]`):

* From `common/src`: `constants/mod.rs` (with `pool.rs`, `shared.rs`),
  `errors.rs`, `math/mod.rs` (`fp.rs`, `fp_core.rs`), `rates/mod.rs` (all six
  submodules), `validation.rs`, `ttl.rs`, `types/pool.rs`, `types/shared.rs`.
* From `contracts/pool/src`: `cache/mod.rs` (with `cache/cash.rs`,
  `cache/report.rs`, `cache/scale.rs`, `cache/shares.rs`), `guards.rs`,
  `interest.rs`, `ops/mod.rs` (so `synced_market`, `renewed_market`,
  `load_leg` are production) with every leg: `borrow.rs`, `flash.rs`,
  `market.rs`, `net_settle.rs`, `recapitalize.rs`, `repay.rs`, `revenue.rs`,
  `seize.rs`, `strategy.rs`, `supply.rs`, `withdraw.rs`.
* `revenue.rs` imports `stellar_access::ownable`, resolved by a second
  `extern crate self as stellar_access` to the `ownable` stand-in.

**Layout.** The `common` modules sit at the root where `common/src/lib.rs`
puts them, so their `crate::` paths resolve. `extern crate self as common`
resolves the pool files' `common::...` paths to them. The cache module is
mounted as `market_cache` and re-exported with `use market_cache as cache`,
so `crate::cache::Cache` and `super::Cache` resolve unchanged. The extra name
avoids an Aeneas clash. Generated Lean refers to `cache.Cache.…` relative to
the crate namespace, and a parameter named `cache` (in `guards.rs`,
`interest.rs`, `flash.rs`) shadows it.

### Pool extraction roots

Charon translates only what these reach (`start_from` in `pool/Cargo.toml`):

* `crate::market_cache::shares`, `crate::market_cache::cash` (minus
  `transfer_out`, which calls the token client).
* `crate::guards`.
* `crate::interest::{global_sync, accrue_chunk, add_protocol_revenue, apply_bad_debt_to_supply_index}`
  (`global_sync` needs the `postextract.sh`
  [workaround](#aeneas-bug-duplicate-parent-clause-field)).
* `crate::ops::flash::{prepare, terms, book_fee, finalize}` (`prepare` checks
  the principal, renews and loads the market, checks the market's flash-loan
  flag, then checks reserves. `finalize` is the flash
  loan's tail after the balance checks: fee booking, entry ceiling and
  commit).
* `crate::rates::scaling`, so the copied RatesAeneas scaling proofs find
  every function they name.
* `crate::rates::simulate::simulate_update_indexes`, used by the Pool's
  read-only `get_bulk_indexes` view. The integration model decodes the
  live Params and State into the simulator's `PoolSyncData` and uses the
  same checked clock as the Supply mutation.
* each leg at its token-free function: `ops::supply::apply`,
  `ops::borrow::accounting`, `ops::withdraw::accounting`,
  `ops::repay::accounting`, `ops::net_settle::apply`, `ops::seize::apply`,
  `ops::recapitalize::accounting`, `ops::strategy::accounting`,
  `ops::revenue::accounting`.
* `ops::supply::apply_batch`, the production Supply entrypoint's body after
  decoding and owner authorization. It reaches the shared `run_batch_with`
  loop through the concrete `SupplyLeg` adapter. The pinned extractor cannot
  translate the higher-ranked closure interface used by the other callers.
  Those callers still use the same loop through the closure adapter.

`opaque = ["crate::storage", "crate::time", "crate::events"]` keeps
signatures only. Their meaning is in `FunsExternal.lean`
([trusted base](#pool-trusted-base)).

Reached through the legs: `Cache::load` (storage reads, `now_ms`),
`Cache::commit` (storage write), `ttl::renew_instance`, the full
`global_sync`, and three event calls: `events::emit_market_value_ceiling`
(`global_sync`), `events::emit_market_state` (`flash::finalize`), and
`events::emit_market_state_batch` (Supply). The SDK's typed vectors and their
iterators are lists in the Lean model. The driver receives typed entries and
never invokes the raw SDK conversion dictionaries.

The roots do not reach token transfers (`Cache::transfer_out`, excluded, and
the `apply` wrappers of borrow, withdraw, repay, recapitalize, strategy and
revenue), other events, the flash-loan callback and balance checks
(`flash::apply`), the other batch entrypoints, `market.rs` and the SDK exports (`lib.rs`, so
also `get_sync_data`).

### Pool stand-ins and shim

| File | Stands in for | Reaches Lean? |
|---|---|---|
| `src/types.rs` | `common::types` | Yes (types only) |
| `src/oracle.rs` | `common::oracle::observation` | No |
| `src/storage.rs` | `contracts/pool/src/storage.rs` | Signatures only (`opaque`) |
| `src/time.rs` | `contracts/pool/src/time.rs` | Signature only (`opaque`) |
| `src/events.rs` | `contracts/pool/src/events.rs` | Signatures only (`opaque`) |
| `src/ownable.rs` | `stellar_access::ownable` | No |

* `src/types.rs`: `types/pool.rs` and `types/shared.rs` verbatim, plus the
  `OracleTolerance` record (fields only) that `validation.rs` names in an
  unreached function. The controller and oracle type files are left out.
* `src/oracle.rs`: the three constants that `validation.rs` imports, with
  production values.
* `src/storage.rs`: production signatures, `unimplemented!()` bodies (never
  run). The reached functions are `read_params`, `read_state`, `write_state`
  and `renew_market`. `market_exists`, `write_params`, `write_rate_model`,
  `load_state` and `load_sync_data` serve only `market.rs` and type-checking.
* `src/time.rs`: `now_ms`.
* `src/events.rs`: five emitter signatures. Two are reached
  ([above](#pool-extraction-roots)), and the other three are called only by
  the `apply` wrappers, `run_batch` and `market.rs`.
* `src/ownable.rs`: `get_owner`, for `ops::revenue::apply` (not a root).

Shim items (`pool/shim`, `pool/shim-macros`) are signature-only. Those that
reach Lean get a meaning in the trusted base. The rest only type-check the
verbatim files.

| Shim item | Reaches Lean | Notes |
|---|---|---|
| `Env` | Yes | Unit struct. `Unit` in `Types.lean` |
| `I256` and its 7 methods, `PartialEq`, `PartialOrd` | Yes | As in the rates shim |
| `Address` | Yes (type only) | Stored in `Cache` (`hub_asset`, `params.asset_id`), never inspected |
| `panic_with_error!`, `assert_with_error!` | — | `panic!` / `if !cond { panic!(..) }`: abort |
| `contracttype`, `contracterror` | — | Identity (the real ones derive host conversions the arithmetic never calls) |
| `Env: Clone`, `Address: Clone` | Yes | `Cache::load` clones env and market key |
| `Storage`, `Instance`, `Env::storage`, `Storage::instance`, `Instance::extend_ttl` | Yes | For verbatim `common/src/ttl.rs` (`renew_instance`, called by `ops::renewed_market`) |
| Type-check-only (below) | No | Compile the verbatim files |

The type-check-only items are `Error`, `Bytes`, `BytesN`, `Symbol`, `String`, `Val`,
`IntoVal`, `TryFromVal`, `Vec` (`new`, `is_empty`, `iter`, `contains`,
`push_back`), `Executable`, `Address::executable`,
`Env::{current_contract_address, invoke_contract}`, `token::Client` (including
`try_transfer`). They serve `validation.rs`, `cash.rs::transfer_out`, the
token/callback half of `flash.rs`, `ops::run_batch` and `withdraw::apply`.
`TryFromVal`, the three `Vec` methods and `try_transfer` serve `ops/mod.rs` and
`withdraw.rs`.

### Pool trusted base

Beyond the [shared assumptions](../README.md#trusted-base), the proofs trust
`lean/PoolAeneas/TypesExternal.lean` and `FunsExternal.lean`. "RA" marks a
model copied from RatesAeneas.

| Item | Models | Definition |
|---|---|---|
| `aeneas_pool_shim.I256` | Host 256-bit integer | `Int` (RA) |
| `I256.{from_i128, to_i128, add, sub, mul, div, rem_euclid, eq, partial_cmp}`, `MIN`, `MAX`, `checked` | Host I256 arithmetic | Exact, trapping outside `[-2^255, 2^255)`. Truncating `div`, Euclidean `rem_euclid`, zero divisor traps (RA) |
| `core.num.I128.checked_pow`, `core.num.U32.abs_diff`, `Option::{unwrap_or_else, map_or, and_then}`, `?` on `Option`, `Range::contains` | Rust core | Per the Rust docs (RA) |
| `aeneas_pool_shim.Address` | `soroban_sdk::Address` | `Nat` handle (as in the controller). Only stored and cloned |
| `core.array.iter.IntoIter T N` | `core::array::IntoIter` | `List T`, not yet yielded |
| `Array…IntoIterator.into_iter` | `<[T; N]>::into_iter` | Elements in order |
| `IntoIter…Iterator.next` | `<array::IntoIter>::next` | Head and tail. `None` when exhausted |
| `I128.Insts.CoreConvertFromU32.from` | `impl From<u32> for i128` | Same integer (always fits) |
| `I128.Insts.CoreConvertFromU64.from` | `impl From<u64> for i128` | Same integer ([note](#from-u64-model)) |
| `core.num.niche_types.NonZeroU64Inner` (type) | `core::num::niche_types::NonZeroU64Inner` | `Std.U64`, the wrapped value. Never inspected |
| `core.num.nonzero.NonZero T Inner` (type) | `core::num::NonZero<T>` | Bare `T` ([note](#nonzero-model)) |
| `core.num.nonzero.NonZero.new` | `NonZero::<u64>::new` | `ok (if x = 0 then none else some x)`. Never panics |
| `core.num.nonzero.NonZero.get` | `NonZero::<u64>::get` | `ok x` |
| `NonZeroU64Inner.Insts.CoreCloneClone.clone` | `<NonZeroU64Inner as Clone>::clone` | `ok x`. Only in the generated `Copy` instance |
| `pool/postextract.sh` | Fix of generated code | Renames the duplicated `ZeroablePrimitive` field ([bug](#aeneas-bug-duplicate-parent-clause-field)) |
| `aeneas_pool_shim.Storage`, `aeneas_pool_shim.Instance` (types) | Storage handles | `Unit` (only TTL extension is called) |
| `Env.Insts.CoreCloneClone.clone`, `Address.Insts.CoreCloneClone.clone` | `Clone` of env / address | `ok` of the same value |
| `Env.storage`, `Storage.instance` | Handle accessors | `ok ()` |
| `Instance.extend_ttl` | Instance TTL (`common::ttl::renew_instance`) | `ok ()`. TTL and host resource traps not modelled |
| `ledgerNowMs` (`opaque`), `time.now_ms` | Ledger ms (`time::now_ms` aborts on `u64` overflow) | Uninterpreted `Result U64` ([note](#storage-and-time)) |
| `storedParams`, `storedState` (`opaque`), `storage.read_params`, `storage.read_state` | Market params/state reads (abort for a missing market) | Uninterpreted functions of the key ([note](#storage-and-time)) |
| `storage.renew_market` | Market TTL extension | `ok ()` |
| `storage.write_state` | Market state write (`Cache::commit`) | `ok ()` ([note](#storage-and-time)) |
| `events.emit_market_value_ceiling` | `MarketValueCeilingEvent` (`interest::global_sync`, when the ceiling held interest) | `ok ()` ([note](#events)) |
| `events.emit_market_state` | Market state snapshot (`ops::flash::finalize`, after commit) | `ok ()` ([note](#events)) |

The array iterator items are reached through `rates::compound`.
`compound_interest_spec` loops over the array's seven divisors in order.

#### From u64 model

`I128.Insts.CoreConvertFromU64.from` is `IScalar.tryMk .I128 x.val`, like the
`u32` model. It always fits (`u64::MAX < 2^127`), so the failure branch is
dead (`i128_from_u64_spec`). Aeneas maps `i128::from(u64)` to this name,
which its Lean library lacks. Reached only via
`rates::compound::compound_interest` (`i128::from(delta_ms)`), so
`compound_interest_spec` and everything above it depend on it.

#### NonZero model

`NonZero T Inner` is the bare `T`. The non-zero invariant is not in the
type, but the model's only constructor (`new`) yields `Some` only for a
non-zero value, as in Rust. `NonZero.new` is modelled at `u64`, the one
instance reached (`NonZeroU64::new(remaining)` in `global_sync`). The
generic call elaborates against it.

#### Storage and time

* `ledgerNowMs` is a Lean `opaque` constant (not an axiom). Theorems hold for
  every value, including failure.
* Leg theorems never inspect `storedParams` or `storedState`. They name the
  synced cache by `ops.synced_market env k = ok c`, and `load_ok` relates
  the loaded cache to stored state.
* A read as a function of the key is sound per leg, because each leg loads its
  market once.
* The written state is the committed cache (`commit_eq`:
  `commit c = ok (snapOf c)`). No leg reads storage after its commit. Host
  write traps (resource limits) are not modelled.

#### Events

An event writes only the host event buffer, which no extracted code reads.
`emit_market_value_ceiling` leaves the cache unchanged
(`global_sync_spec_of_inv`). `emit_market_state` receives the committed
cache (`commit_eq`), described by `flash_finalize_keeps_ceiling`.

### Aeneas bug: duplicate parent-clause field

This bug affects Aeneas `nightly-2026.11.12-0d21a9e` with its bundled Charon
`454586e`.

**Bug.** A trait with two parent clauses for the *same* trait (here two
`Copy` bounds) gets two structure fields of the same name, which Lean
rejects. `core::num::nonzero::ZeroablePrimitive` is
`trait ZeroablePrimitive: Sized + Copy + Sealed { type NonZeroInner: Sized + Copy; }`.
Charon turns the associated type into a parameter, which gives the parent
clauses `Self: Copy` and `Self::NonZeroInner: Copy`, and Aeneas emits:

```lean
structure core.num.nonzero.ZeroablePrimitive (Self : Type _) (Self_NonZeroInner : Type _) where
  markerCopyInst : core.marker.Copy Self
  markerCopyInst : core.marker.Copy Self_NonZeroInner   -- error: already declared
```

`global_sync` reaches it through `NonZeroU64::new` and `get`. Charon's
`--hide-marker-traits`, `--remove-unused-clauses`, `--opaque` and
`--exclude` (on the trait) do not avoid it.

**Minimal reproduction** (for an upstream issue), independent of `core`:

```rust
pub trait Zeroable: Copy { type Inner: Copy; }
impl Zeroable for u64 { type Inner = u64; }
pub fn get<T: Zeroable>(x: T) -> T { x }
pub fn use_it(x: u64) -> u64 { get(x) }
```

`charon cargo --preset=aeneas` then `aeneas -backend lean` produce
`structure Zeroable (Self) (Self_Inner) where coremarkerCopyInst : core.marker.Copy Self;
coremarkerCopyInst : core.marker.Copy Self_Inner` and an instance with the
duplicated field. `lake env lean` reports
``Field `coremarkerCopyInst` has already been declared``. The expected result
is distinct names (for example a numeric suffix, as Aeneas does for other
clashes).

**Workaround.** `pool/postextract.sh` (run by `run.sh` after Aeneas, before
the build) renames the *second* field to `markerCopyInst1` in exactly three
places: the structure declaration and its `parentClauses` attribute
(`Types.lean`), and `u64`'s instance
`U64.Insts.CoreNumNonzeroZeroablePrimitiveNonZeroU64Inner` (`Funs.lean`).
Semantics are preserved. Field names are labels (types, order and values
unchanged). No generated function reads either field (`Copy` marker
instances, no computational content). `NonZero::new` and `get` are external
models that ignore the instance. Each substitution must match exactly once
or the script fails, so changed Aeneas output is noticed. Production code
stays verbatim.

### Pool copied proofs

**Generated copies.** `Host`, `MulDiv`, `Scaling`, `FloorCeilCore`,
`FloorCeilRescale`, `FloorCeilRoundTrip`, `HalfUp`, `HalfUpDivInt`: the
same-named files in `lean/RatesAeneas/Proofs/`, renamed
`RatesAeneas` to `PoolAeneas`, `rates_aeneas` to `pool_aeneas`,
`aeneas_soroban_shim` to `aeneas_pool_shim`, `constants.production.` to `constants.`,
written by `../sync_copies.py`. `run.sh` fails if one is stale.

**Hand-adapted copies** (same renaming, provenance comment each):
`FloorCeilScaling`, `FloorCeilResolve`, `Withdrawal`.

* With the generated copies they supply `mul_div_floor_spec`,
  `mul_div_ceil_spec`, `mul_div_half_up_spec`,
  `mul_div_floor_saturating_spec`, `ray_mul_floor_spec`, `ray_mul_ceil_spec`,
  `ray_div_floor_spec`, `ray_div_ceil_spec`, `ray_to_asset_floor_spec`,
  `unscale_supply_floor_spec` and `from_asset_spec`. For the legs, they supply
  `resolve_repay_spec`, `resolve_net_settle_spec` and
  `resolve_withdrawal_spec` (with `exists_isFloor` and `exists_isCeil`).
* `FloorCeilResolve` omits `i128_saturating_sub_val` and
  `protocol_fee_shares_spec` (the pool's own are in `Accrual.lean`).
* `Withdrawal` keeps only `resolve_withdrawal_spec` and its two arithmetic
  lemmas. It imports the pool's `RatesHalfUpWrappers` and `RatesIndex` and
  opens `PoolAeneas.RatesProofs` for `ray_mul_spec` and `ray_to_asset_spec`.

**Accrual copies.** `RatesHalfUpWrappers`, `RatesCurveBase`, `RatesCurve`,
`RatesCurveRates`, `RatesIndex` copy `HalfUpWrappers`, `CurveBase`, `Curve`,
`CurveRates`, `Index`, with the same renaming plus
`types.MarketParams` to `types.pool.MarketParams`, in namespace
`PoolAeneas.RatesProofs` because names clash with pool lemmas (for example
`ray_checked_add_spec`, `ray_eq_eq`, `bps_val`). They supply
`calculate_borrow_rate_spec`, `utilization_spec`, `update_borrow_index_spec`,
`calculate_supplier_rewards_spec`, `ray_mul_spec` and the `Ray` `Ord`
min/max specs `accrue_step_spec` uses. `RatesCurveRates` omits
`calculate_deposit_rate_spec` and `range_contains_eq`
(`calculate_deposit_rate` is unreachable from the pool roots).

**Pool-local differences:**

* `RatesHalfUpWrappers.lean` adds `ray_div_spec` (`utilization` calls
  `Ray::div`). It omits `ray_try_div_spec` (`Ray::try_div` not extracted) and
  `ray_try_mul_spec` (the pool's copy is in `Wrappers.lean`).
* `RatesCurveBase.lean` adds `utilization_spec` (result in `[0, RAY]`) and
  `ray_ge_eq`.
* `FloorCeilScaling.lean` adds `ray_div_floor_saturating_spec`, through which
  `calculate_scaled_cap_spec` is proved (`calculate_scaled_cap` calls
  `Ray::div_floor_saturating`).

### Pool rebuild

```sh
export AENEAS_HOME=/path/to/aeneas-nightly-2026.11.12-0d21a9e   # the pinned release
export PATH=$HOME/.elan/bin:$PATH
cd verification/aeneas/pool
mkdir -p target/llbc
"$AENEAS_HOME/charon" cargo --preset=aeneas --dest-file target/llbc/pool_aeneas.llbc
"$AENEAS_HOME/aeneas" -backend lean -dest ../lean/PoolAeneas -split-files target/llbc/pool_aeneas.llbc
rm -f ../lean/PoolAeneas/*_Template.lean
./postextract.sh ../lean/PoolAeneas
python3 ../qualify_discriminants.py ../lean/PoolAeneas/Types.lean
cd ../lean
lake build PoolAeneas
```

Charon reads the roots and the `transfer_out` exclusion from
`[package.metadata.charon]` in `pool/Cargo.toml`. The `*_Template.lean`
files list the external declarations whose meanings live in
`FunsExternal.lean` and `TypesExternal.lean`. After a re-extraction, diff
them against those files before deleting them.
