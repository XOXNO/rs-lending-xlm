# Extraction Crates, Trusted Models, and Aeneas Workarounds

This guide explains how production Rust is extracted into Lean 4 for the **Controller**, **Pool**, and **Entrypoints / SorobanBridge** proof suites, what their external shims model, and which small post-extraction workarounds keep Aeneas happy.

* For the proved theorems themselves, see [controller.md](controller.md) and [pool.md](pool.md) (and [oracle.md](oracle.md) for `OracleAeneas`, which documents its own small crate inline).
* For pinned tool versions and global trust assumptions, see [../README.md](../README.md#trusted-base).
* Shared Soroban SDK models (`I256`, `U256`, `Vec`, `Map`, `Address`, storage codecs, and host bridges) are provided by `soroban-lean` (`SorobanLean` and `SorobanLeanAeneas`), while pure rounding predicates (`IsFloor`, `IsCeil`, `IsHalfUp`) live in `lean/FixedPoint/`.

---

## Controller

### Controller extraction crate

`verification/aeneas/controller/` is a standalone Cargo workspace (members `.` and `shim`) kept completely separate from the root Wasm build. `src/lib.rs` aliases `extern crate self as common;` so `common::...` imports inside controller files resolve locally.

**Compiled verbatim from production via `#[path]`:**
* `common/src/constants/` and `contracts/controller/src/constants.rs`.
* `common/src/math/{fp,fp_core}.rs` (`fp_core` remains private, so controller code only reaches it through typed `fp` wrappers).
* `common/src/rates/{scaling,value}.rs`.
* `contracts/controller/src/positions/liquidation/{curve,math,plan,apply}.rs`.

**Scripted adaptation for higher-ranked `fn` pointers:**
* `controller/gen_totals.py` (invoked automatically by `controller/extract.sh`) generates `src/risk/totals.rs` from `contracts/controller/src/risk/totals.rs`, replacing the `fn(&Env, Ray, Ray, Wad) -> Wad` function-pointer parameter of `sum_debt_usd_loaded` with a two-variant enum `DebtValue { HalfUp, Ceil }` dispatching to `position_value` and `position_value_ceil`. Each of its four text replacements must match exactly once, so any upstream change in `totals.rs` fails extraction loudly ([issue 2](#controller-aeneas-issues)).

**Stand-ins and opaque boundaries** (verified against production by `../check_standins.py`):
* **Data types & validation (`src/types.rs`, `src/errors.rs`, `src/validation.rs`, `src/payment_legs.rs`):** Field-for-field copies of `SpokeConfig`, `HubAssetKey`, `PriceFeed(Raw)`, `MarketIndex(Raw)`, `AccountPosition(Raw)`, `DebtPosition(Raw)`, `PaymentTuple`, `SeizeEntry`, `RepayEntry`, `LiquidationResult`, `Account` (without `mode`), `From` conversions, `expect_invariant`, `require_positive_amount`, `require_non_empty_payments`, and `aggregate_positive_payments` / `aggregate_payment_amount` (`transfer_amount_measured` is opaque).
* **Explicit loop iterators (`src/storage.rs`):** Rewrites `iter_typed_positions` and `iter_debt_positions` from `.iter().map(...)` into an explicit vector-building loop because Aeneas does not translate `impl Iterator` return types.
* **Context & opaque external calls (`src/context.rs` and Charon `--opaque`):** Keeps `cached_price` and `cached_market_index` faithful to production while leaving storage cleanup, cross-contract pool calls (`fetch_market_index`, `pool_seize_positions_call`, `apply_repay_batch`, `apply_withdraw_batch`), spoke-flag checks (`enforce_spoke_asset_flags`), and `execute_bad_debt_cleanup` as opaque signatures interpreted in `FunsExternal.lean`.

**Shim (`controller/shim/`, package `aeneas-soroban-shim`):** Provides signature-only stubs for `Env`, `I256`, `Error`, `Address`, `Vec<T>` (`VecIter<T>`), `Map<K, V>`, `panic_with_error!`, and `assert_with_error!`.

### Controller trusted base

In addition to the [global trusted base](../README.md#trusted-base), `lean/ControllerAeneas/TypesExternal.lean` and `FunsExternal.lean` model external items using `SorobanLeanAeneas.SdkModels`:

* **`I256` & Rust `core` primitives:** Exact mathematical integers that trap outside `[-2^255, 2^255)` or on division by zero (matching the Soroban host), alongside standard Rust semantics for `checked_pow`, `abs_diff`, `i128::from(u32)`, `i128::saturating_mul`, `Option` combinators, and `Iterator::{all, find}`.
* **`Address`:** Modeled as a `Nat` handle (`clone` is identity; equality compares handles).
* **`Vec<T>`:** Modeled as Lean `List T` (`Vec::new` = `[]`, `push_back` appends, `iter` / `into_iter` walk front-to-back, `get` returns `None` out of bounds, `set` traps out of bounds, `remove` shifts elements). Soroban's `u32::MAX` length ceiling is not modeled; pushed outputs in our theorems never exceed input length.
* **`Map<K, V>`:** Modeled as an association list `List (K × V)` (`get` returns the first match, `set` updates in place or appends, `keys` and `iter` traverse the list). Because theorems quantify over arbitrary lists, they automatically hold for Soroban's sorted, duplicate-free host maps (where uniqueness matters, theorems state `(keys).Nodup` explicitly).
* **`Context` caches (`src/context.rs`):** Models the two caches read by risk and liquidation math—`token_prices` (`Map<Address, PriceFeedRaw>`) and `market_indexes` (`Map<HubAssetKey, MarketIndexRaw>`):
  * `cached_price` and `cached_market_index` follow production (aborting on missing prices or uncached failures).
  * `load_markets` populates missing prices and market indexes while preserving existing cache entries.
  * Surrounding host state (`poolIndex`, `oraclePrice`, `poolAddress`, `spokeConfigOf`, `spokeAssetConfig`, `spokeExitOk`, `spokeFlagsAllow`, `transferReceived`) and external batch/cleanup hooks (`apply_repay_batch`, `apply_withdraw_batch`, `pool_seize_positions_call`, `cleanup_account_if_empty`, `update_or_remove_supply_position`, `execute_bad_debt_cleanup`, `repays_every_debt_leg`) are Lean `opaque` definitions—not axioms—so theorems hold universally across every possible environment behavior.

### Controller copied proofs

* **Synced automatically (`../sync_copies.py`):** `Host`, `MulDiv` (`mul_div_floor_spec`), `FloorCeilRescale`, `HalfUp` (`mul_div_half_up_spec`), and `HalfUpDivInt` (`div_by_int_half_up`) are namespace-renamed copies of their `RatesAeneas` counterparts.
* **Locally adapted:** `FloorCeilCore` (`mul_div_ceil_spec`), `Saturating.lean` (`mul_div_floor_saturating`), and `Scaling.lean` (`unscale_borrow_ceil_spec`, `unscale_supply_floor_isFloor`) omit unextracted `RatesAeneas` functions.

### Controller rebuild

```sh
export AENEAS_HOME=/path/to/aeneas-nightly-2026.11.12-0d21a9e
ALLOW_DRIFT=1 ./run.sh controller
```

Under the hood, `controller/extract.sh` runs `gen_totals.py`, invokes `charon cargo --preset=aeneas --inline-anon-consts ...`, translates `target/llbc/controller.llbc` into `lean/ControllerAeneas/`, strips `*_Template.lean`, and runs `controller/postextract.sh`.

### Controller Aeneas issues

Five upstream Charon/Aeneas quirks explain the small adaptations above:

1. **Short-circuit `while` condition on derived-`PartialOrd` newtypes:** `while remaining_excess_usd > Wad::ZERO && current_index > 0` in `process_excess_payment` triggers an internal Aeneas error (`InterpAbs.ml`). Passing Charon's `--inline-anon-consts` in `extract.sh` resolves it cleanly without changing any other function's generated Lean.
2. **Higher-ranked `fn(&Env, ...)` pointers:** Aeneas does not yet support functions parameterized by higher-ranked `fn` pointers or `Fn(&Env, ...)` closures; `gen_totals.py` replaces the two-target pointer in `sum_debt_usd_loaded` with the `DebtValue` enum ([see above](#controller-extraction-crate)).
3. **Default `Iterator` methods emitted in trait instances:** Aeneas emits `all` and `find` fields inside `VecIter`'s `Iterator` instance even though Aeneas's Lean `Iterator` class omits them. `controller/postextract.sh` strips those two unused fields (failing if the pattern ever changes).
4. **Parameter names shadowing module paths:** A parameter named `account` or `payments` causes Aeneas to emit `account.f` for `crate::account::f`, which Lean parses as struct projection. Naming the backing modules `account_store` and `payment_legs` (re-exported as `crate::account` and `crate::payments`) avoids the collision.
5. **Closures with mutable captures:** `repays_every_debt_leg` passes a closure capturing `&mut Context` to `Iterator::all`, generating an incompatible `FnMut` signature in Lean. We keep `repays_every_debt_leg` opaque and prove caller theorems for any boolean result.

---

## Pool

### Pool extraction crate

`verification/aeneas/pool/` is likewise an isolated Cargo workspace (`pool-aeneas`) outside the Wasm workspace.

* **Compiled verbatim via `#[path]`:**
  * From `common/src`: `constants`, `errors.rs`, `math/{fp,fp_core}.rs`, all six `rates/` submodules, `validation.rs`, `ttl.rs`, and `types/{pool,shared}.rs`.
  * From `contracts/pool/src`: `cache/` (`cash.rs`, `report.rs`, `scale.rs`, `shares.rs`, mounted as `market_cache` and re-exported as `cache` to avoid parameter-name shadowing), `guards.rs`, `interest.rs`, and `ops/mod.rs` with every operation leg (`borrow`, `flash`, `market`, `net_settle`, `recapitalize`, `repay`, `revenue`, `seize`, `strategy`, `supply`, `withdraw`).

### Pool extraction roots

Charon starts from `[package.metadata.charon]` in `pool/Cargo.toml`:
* Cache share/cash logic (`market_cache::shares`, `market_cache::cash` excluding `transfer_out`), `guards`, `rates::scaling`, and `interest::{global_sync, accrue_chunk, add_protocol_revenue, apply_bad_debt_to_supply_index}`.
* Flash-loan accounting (`ops::flash::{terms, book_fee, finalize}`) and every market operation's token-free core (`supply::apply`, `borrow::accounting`, `withdraw::accounting`, `repay::accounting`, `net_settle::apply`, `seize::apply`, `recapitalize::accounting`, `strategy::accounting`, `revenue::accounting`), which naturally pull in `Cache::load`, `Cache::commit`, and `ttl::renew_instance`.
* `crate::storage`, `crate::time`, and `crate::events` are marked `opaque` in Charon; external token-transfer wrappers, flash callbacks (`flash::apply`), `run_batch`, `ops::market`, and contract entrypoints in `lib.rs` are not extracted in `PoolAeneas` (contract-level entrypoints and flash/market flows are covered separately in `EntrypointsAeneas` and `SorobanBridge.PoolHost`).

### Pool stand-ins and shim

| File | Role | Reaches Lean? |
|---|---|---|
| `src/types.rs`, `src/oracle.rs`, `src/ownable.rs` | Verbatim `types/{pool,shared}.rs` plus minimal `OracleTolerance`, constants, and `get_owner` stub so unextracted siblings compile | Types only |
| `src/storage.rs`, `src/time.rs`, `src/events.rs` | Production signatures marked `opaque` (`read_params`, `read_state`, `write_state`, `renew_market`, `now_ms`, event emitters) | Signatures only |
| `pool/shim/`, `pool/shim-macros/` | Signature-only `soroban-sdk` stand-in (`Env`, `I256`, `Address`, `Storage`/`Instance` TTL hooks, `panic_with_error!`, `assert_with_error!`, identity `#[contracttype]` / `#[contracterror]`) | Signatures only |

### Pool trusted base

`lean/PoolAeneas/TypesExternal.lean` and `FunsExternal.lean` interpret the opaque signatures above (reusing `SorobanLeanAeneas.SdkModels` for host types):

* **Host arithmetic & Rust `core`:** Same trapping 256-bit `I256` model and Rust `core` helpers as `RatesAeneas` and `ControllerAeneas`, plus:
  * **Array iterators (`core.array.iter.IntoIter`):** Modeled as `List T` yielding the 7 Taylor-series divisors in `rates::compound::compound_interest` in order.
  * **`From<u32>` and `From<u64>` for `i128` (`from-u64-model`):** Exact integer injection (`u64::MAX < 2^127`, so conversion never overflows; proved by `i128_from_u64_spec` for `compound_interest`).
  * **`NonZero<u64>` (`nonzero-model`):** Modeled as bare `U64` where `NonZero.new` returns `none` on `0` and `some x` otherwise (used by `NonZeroU64::new(remaining)` in `global_sync`).
* **Storage, time, TTL, and events (`storage-and-time`, `events`):**
  *<a id="from-u64-model"></a><a id="nonzero-model"></a><a id="storage-and-time"></a><a id="events"></a> `ledgerNowMs`, `storedParams`, and `storedState` are Lean `opaque` definitions (not axioms), so theorems hold for every ledger timestamp and stored state—including read failures.
  * Each leg loads its market once (`load_ok` ties the loaded `Cache` to `storedState`) and writes its final snapshot once at the end (`commit_eq` proves `Cache::commit` returns `snapOf c`).
  * TTL extensions (`renew_market`, `Instance.extend_ttl`) and event emitters (`emit_market_value_ceiling`, `emit_market_state`) return `ok ()` without mutating `Cache` accounting fields.

### Aeneas bug: duplicate parent-clause field

In Aeneas `nightly-2026.11.12-0d21a9e`, `global_sync`'s use of `NonZeroU64` pulls in `core::num::nonzero::ZeroablePrimitive`, which carries two `Copy` bounds (`Self: Copy` and `Self::NonZeroInner: Copy`). Aeneas emits both parent-clause fields under the same name `markerCopyInst`, which Lean rejects as a duplicate structure field.

`pool/postextract.sh` renames the second field to `markerCopyInst1` in the three generated occurrences (`Types.lean` and `Funs.lean`), failing immediately if the match count ever changes. Because `Copy` is a zero-content marker trait and `NonZero` uses an external model, runtime and mathematical semantics are untouched.

### Pool copied proofs

* **Synced automatically (`../sync_copies.py`):** `Host`, `MulDiv`, `Scaling`, `FloorCeilCore`, `FloorCeilRescale`, `FloorCeilRoundTrip`, `HalfUp`, and `HalfUpDivInt` are generated from `RatesAeneas/Proofs/` with `PoolAeneas` namespaces.
* **Adapted for `PoolAeneas`:** `FloorCeilScaling` (adds `ray_div_floor_saturating_spec` and `calculate_scaled_cap_spec`), `FloorCeilResolve`, `Withdrawal`, and the `PoolAeneas.RatesProofs` accrual copies (`RatesHalfUpWrappers`, `RatesCurveBase`, `RatesCurve`, `RatesCurveRates`, `RatesIndex`, `RatesTypedWrappers`) match the exact subset of rate helpers reachable from pool roots.

### Pool rebuild

```sh
export AENEAS_HOME=/path/to/aeneas-nightly-2026.11.12-0d21a9e
ALLOW_DRIFT=1 ./run.sh pool
```

---

## Entrypoints and `SorobanBridge`

Alongside the four core arithmetic libraries, `verification/aeneas/` includes two cross-cutting layers verified by `./run.sh`:

* **`EntrypointsAeneas` (`verification/aeneas/entrypoints/`):** Extracts contract-level entrypoints and guards across pool market initialization/flash-loan flows, controller strategy hooks, `contracts/defindex-strategy/`, and `contracts/swap-aggregator/` into `lean/EntrypointsAeneas/`.
* **`SorobanBridge` (`lean/SorobanBridge/`):** Connects all five Aeneas libraries (`RatesHost`, `PoolHost`, `ControllerHost`, `OracleHost`, and `ProtocolFlows`) to `soroban-lean` (`SorobanLean.Host`, `SorobanLean.SDK.StorageCodecs`, and `SorobanLeanAeneas`), proving that our per-crate external `I256`/`U256`/host models match the canonical Soroban host specification and establishing end-to-end token-conservation and non-drainage properties across stateful ledger transitions.
